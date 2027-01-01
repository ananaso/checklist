/// The version of the app and server, `major.minor.patch`. Keep it the same as
/// `version` in the app's pubspec.yaml (a test checks).
///
/// Bump major for a breaking change to the API or the data: an app and a
/// server with different major versions refuse to work together.
const appVersion = '2.10.0';

/// Whether an app at [appVersion] can use a server at [serverVersion]. Null
/// stands for a server too old to report its version.
bool isCompatibleServer(String? serverVersion) =>
    serverVersion != null &&
    majorVersion(serverVersion) == majorVersion(appVersion);

int? majorVersion(String version) => int.tryParse(version.split('.').first);
