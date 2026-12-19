`upstream_tls_*.pem`: a self-signed certificate for `svc.example.test`,
test-only, used by `overrides_test.dart` to check that an overridden
connection still validates TLS against the original host name. Not a
secret: it secures nothing.
