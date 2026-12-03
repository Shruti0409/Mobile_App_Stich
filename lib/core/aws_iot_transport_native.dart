import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

MqttClient createClient(Uri signedUri, String clientId) {
  return MqttServerClient.withPort(
    signedUri.replace(scheme: 'wss', port: 443).toString(),
    clientId,
    443,
  )
    ..useWebSocket = true
    ..websocketProtocols = ['mqtt'];
}
