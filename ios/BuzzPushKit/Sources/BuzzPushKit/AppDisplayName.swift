import Foundation

/// The app's name in text the user sees: `CFBundleDisplayName` of the running
/// app or extension, which a distributor sets with `APP_DISPLAY_NAME`.
public let appDisplayName =
  Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Buzz"
