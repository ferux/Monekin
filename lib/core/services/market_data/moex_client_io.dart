import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/io_client.dart';

Future<IOClient> createMoexClient() async {
  // https://gu-st.ru/content/lending/russian_trusted_root_ca_pem.crt
  final root = await rootBundle.load('assets/resources/moex_root.pem');
  final context = SecurityContext(withTrustedRoots: true)
    ..setTrustedCertificatesBytes(
      root.buffer.asUint8List(root.offsetInBytes, root.lengthInBytes),
    );

  return IOClient(
    HttpClient(context: context)
      ..connectionTimeout = const Duration(seconds: 6),
  );
}
