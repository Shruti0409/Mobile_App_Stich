import 'dart:async';
import 'dart:convert';

import 'package:amplify_auth_cognito/amplify_auth_cognito.dart';
import 'package:amplify_flutter/amplify_flutter.dart';
import 'package:aws_signature_v4/aws_signature_v4.dart';
import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';

import 'aws_iot_config.dart';
import 'aws_iot_transport_stub.dart'
    if (dart.library.io) 'aws_iot_transport_native.dart'
    if (dart.library.js_interop) 'aws_iot_transport_web.dart' as transport;

class AwsIotService {
  final ValueNotifier<bool> isConnected = ValueNotifier<bool>(false);
  final StreamController<String> _messageController =
      StreamController<String>.broadcast();

  MqttClient? _client;
  String? _clientId;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>?
      _updatesSubscription;
  bool _disposed = false;

  Stream<String> get messages => _messageController.stream;

  Future<void> connect() async {
    if (_disposed) {
      throw const AwsIotException('The AWS IoT service has been disposed.');
    }
    if (isConnected.value) return;
    if (_client != null) await disconnect();
    if (AwsIotConfig.endpoint.isEmpty ||
        AwsIotConfig.endpoint.contains('/') ||
        AwsIotConfig.endpoint.contains(':')) {
      throw const AwsIotException(
        'Set AwsIotConfig.endpoint to your AWS IoT data endpoint hostname '
        'in aws_iot_config.dart. Do not include a scheme or path.',
      );
    }

    late final MqttClient client;
    try {
      final session = await Amplify.Auth.fetchAuthSession();
      if (!session.isSignedIn) {
        throw const AwsIotException(
          'Amplify reports no active Cognito sign-in session. Sign out, sign '
          'back in, and try connecting again.',
        );
      }
      if (session is! CognitoAuthSession) {
        throw AwsIotException(
          'Amplify returned an unexpected auth session '
          '(${session.runtimeType}); the Cognito auth plugin may not be '
          'configured.',
        );
      }

      final credentials = session.credentialsResult.valueOrNull;
      if (credentials == null) {
        final detail = session.credentialsResult.exception?.message;
        throw AwsIotException(
          'You are signed in, but Cognito Identity Pool credentials are '
          'unavailable${detail == null ? '.' : ': $detail'}',
        );
      }

      final identityId = session.identityIdResult.valueOrNull;
      if (identityId == null) {
        final detail = session.identityIdResult.exception?.message;
        throw AwsIotException(
          'You are signed in, but Cognito did not provide an Identity Pool ID'
          '${detail == null ? '.' : ': $detail'}',
        );
      }
      final clientId =
          '${AwsIotConfig.clientIdPrefix}_${identityId}_${DateTime.now().microsecondsSinceEpoch}';
      final signer = AWSSigV4Signer(
        credentialsProvider: AWSCredentialsProvider(credentials),
      );
      final signedUri = await signer.presign(
        AWSHttpRequest.get(Uri.https(AwsIotConfig.endpoint, '/mqtt')),
        credentialScope: AWSCredentialScope(
          region: AwsIotConfig.region,
          service: AWSService.iotCore,
        ),
        serviceConfiguration: const ServiceConfiguration(
          omitSessionToken: true,
        ),
        expiresIn: const Duration(minutes: 5),
      );
      client = transport.createClient(signedUri, clientId)
        ..setProtocolV311()
        ..keepAlivePeriod = 30
        ..connectTimeoutPeriod = 15000
        ..onConnected = () {
          if (_disposed) return;
          isConnected.value = true;
          _updatesSubscription ??= client.updates?.listen(_handleMessages);
          client.subscribe(AwsIotConfig.commandTopic, MqttQos.atLeastOnce);
        }
        ..onDisconnected = () {
          if (!_disposed) isConnected.value = false;
        };

      _client = client;
      _clientId = clientId;
      final status = await client.connect();
      if (status?.state != MqttConnectionState.connected) {
        throw const AwsIotException(
          'AWS IoT did not accept the connection. Check that the signed-in '
          'Cognito Identity Pool role has the required AWS IoT permissions.',
        );
      }
    } on Exception catch (error) {
      final client = _client;
      if (client != null) {
        await _clearClient(client);
      }
      if (error is AwsIotException) rethrow;
      throw AwsIotException(
        'Could not connect to AWS IoT: $error. Check Cognito Identity Pool '
        'credentials, the IoT IAM policy, and outbound HTTPS/WebSocket access.',
      );
    }
  }

  void publishTestTelemetry() {
    final client = _client;
    final clientId = _clientId;
    if (_disposed || !isConnected.value || client == null || clientId == null) {
      throw const AwsIotException(
        'Connect to AWS IoT before sending test telemetry.',
      );
    }

    final payload = MqttClientPayloadBuilder()
      ..addString(jsonEncode({
        'source': 'flutter_app_connection_test',
        'device': clientId,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
      }));
    final message = payload.payload;
    if (message == null) {
      throw const AwsIotException('Could not encode test telemetry.');
    }

    client.publishMessage(
      AwsIotConfig.telemetryTopic,
      MqttQos.atLeastOnce,
      message,
    );
  }

  void _handleMessages(List<MqttReceivedMessage<MqttMessage>> messages) {
    for (final received in messages) {
      final message = received.payload;
      if (message is MqttPublishMessage) {
        _messageController.add(
          MqttPublishPayload.bytesToStringAsString(message.payload.message),
        );
      }
    }
  }

  Future<void> disconnect() async {
    final client = _client;
    if (client != null) {
      await _clearClient(client);
    }
    isConnected.value = false;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await disconnect();
    await _messageController.close();
    isConnected.dispose();
  }

  Future<void> _clearClient(MqttClient client) async {
    if (identical(_client, client)) {
      _client = null;
      _clientId = null;
    }
    await _updatesSubscription?.cancel();
    _updatesSubscription = null;
    client.disconnect();
    if (!_disposed) isConnected.value = false;
  }
}

class AwsIotException implements Exception {
  const AwsIotException(this.message);

  final String message;

  @override
  String toString() => message;
}
