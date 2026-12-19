import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'secret_backend.dart';

SecretBackend defaultSecretBackend() =>
    const FlutterSecretBackend(FlutterSecureStorage());
