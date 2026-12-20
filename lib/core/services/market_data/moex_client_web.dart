import 'package:http/http.dart' as http;

Future<http.Client> createMoexClient() async => http.Client();
