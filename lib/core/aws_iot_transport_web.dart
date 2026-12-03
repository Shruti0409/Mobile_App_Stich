import 'package:mqtt_client/mqtt_browser_client.dart';
import 'package:mqtt_client/mqtt_client.dart';

MqttClient createClient(Uri signedUri, String clientId) {
  return MqttBrowserClient.withPort(
    signedUri.replace(scheme: 'wss', port: 443).toString(),
    clientId,
    443,
  )..websocketProtocols = ['mqtt'];
}
