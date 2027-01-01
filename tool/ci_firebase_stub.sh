#!/usr/bin/env bash
# Skriver en stub af lib/firebase_options.dart, så appen kan analyseres og testes
# i CI. Den rigtige fil er git-ignoreret (`flutterfire configure`) og røres aldrig.
# Stubben svarer til den, tool/e2e.sh skriver, og indeholder ingen nøgler.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
OPTIONS="lib/firebase_options.dart"

if [ -e "$OPTIONS" ]; then
  echo "$OPTIONS findes allerede og røres ikke"
  exit 0
fi

cat > "$OPTIONS" <<'DART'
// STUB genereret af tool/ci_firebase_stub.sh. Erstattes af `flutterfire configure`.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;

class DefaultFirebaseOptions {
  static const FirebaseOptions currentPlatform = FirebaseOptions(
    apiKey: 'stub',
    appId: 'stub',
    messagingSenderId: 'stub',
    projectId: 'demo-skafferiet',
  );
}
DART
echo "Skrev stub: $OPTIONS"
