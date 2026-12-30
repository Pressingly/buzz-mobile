/// The app's name in text the user sees. A distributor sets its own with
/// `--dart-define=BUZZ_APP_NAME=…`; see "Distributor app identity" in README.md.
///
/// Not for protocol values, storage keys or the User-Agent, which stay Buzz's.
const appName = String.fromEnvironment('BUZZ_APP_NAME', defaultValue: 'Buzz');
