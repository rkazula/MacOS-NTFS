import Foundation

/// Installs the privileged helper. Needs the administrator password once.
public enum HelperInstaller {
    public static let label = "com.ntfsmanager.helper"
    static let helperPath = "/Library/PrivilegedHelperTools/com.ntfsmanager.helper"
    static let mkntfsPath = "/Library/PrivilegedHelperTools/ntfsmanager-mkntfs"
    static let plistPath = "/Library/LaunchDaemons/com.ntfsmanager.helper.plist"

    public struct Failure: Error { public let message: String }

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    static func launchdPlist(uid: uid_t, buildId: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(helperPath)</string>
                <string>--uid</string>
                <string>\(uid)</string>
                <string>--build-id</string>
                <string>\(buildId)</string>
            </array>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key><true/>
        </dict>
        </plist>
        """
    }

    /// The shell script (run as root) that installs and starts the helper.
    public static func installScript(resources: String, uid: uid_t, buildId: String) -> String {
        """
        set -e
        launchctl bootout system/\(label) 2>/dev/null || true
        mkdir -p /Library/PrivilegedHelperTools
        cp \(quoted(resources + "/ntfshelperd")) \(helperPath)
        cp \(quoted(resources + "/mkntfs")) \(mkntfsPath)
        chown root:wheel \(helperPath) \(mkntfsPath)
        chmod 755 \(helperPath) \(mkntfsPath)
        cat > \(plistPath) <<'NTFSM_PLIST'
        \(launchdPlist(uid: uid, buildId: buildId))
        NTFSM_PLIST
        chown root:wheel \(plistPath)
        chmod 644 \(plistPath)
        launchctl bootstrap system \(plistPath)
        """
    }

    public static func uninstallScript() -> String {
        """
        launchctl bootout system/\(label) 2>/dev/null || true
        rm -f \(plistPath)
        rm -f \(helperPath)
        rm -f \(mkntfsPath)
        rm -f /var/run/ntfsmanager.sock
        """
    }

    /// The build id of the helper shipped inside this app bundle.
    public static var bundledBuildId: String {
        Bundle.main.object(forInfoDictionaryKey: "NTFSMBuildId") as? String ?? "dev"
    }

    public static func install() throws {
        guard let resources = Bundle.main.resourcePath else { throw Failure(message: "Brak zasobów aplikacji.") }
        try runAsAdministrator(installScript(resources: resources, uid: getuid(), buildId: bundledBuildId))
    }

    public static func uninstall() throws {
        try runAsAdministrator(uninstallScript())
    }

    /// Shows the system password prompt and runs the script as root.
    static func runAsAdministrator(_ script: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfsm-install-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("install.sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let apple = "do shell script \"/bin/sh \" & quoted form of \"\(file.path)\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", apple]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        try p.run()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Failure(message: message.contains("-128") ? "Anulowano." : "Instalacja nie powiodła się. \(message)")
        }
    }
}
