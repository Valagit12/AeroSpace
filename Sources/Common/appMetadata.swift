// AeroSpace Plus, a fork of AeroSpace: its own app, ID, socket, config and command,
// so it installs and runs side by side with the official AeroSpace.
public let stableAeroSpaceAppId: String = "io.github.valagit12.aerospace-plus"
#if DEBUG
    public let aeroSpaceAppId: String = "io.github.valagit12.aerospace-plus.debug"
    public let aeroSpaceAppName: String = "AeroSpace Plus-Debug"
#else
    public let aeroSpaceAppId: String = stableAeroSpaceAppId
    public let aeroSpaceAppName: String = "AeroSpace Plus"
#endif
