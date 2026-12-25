import Combine
import Foundation

@MainActor
final class Doorstopper: ObservableObject {
    enum Status: Equatable {
        case off
        case on(until: Date?)
        /// System sleep is disabled, but not by an AwakeMenu session.
        case disabledElsewhere
        case unavailable(String)
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var isBusy = false
    @Published private(set) var lastError: String?

    private var timer: AnyCancellable?

    /// Session lengths offered in the menu, in minutes; nil keeps the Mac awake until stopped.
    static let minuteOptions: [Int?] = [30, 60, 120, 240, nil]

    init() {
        refresh()
    }

    func refresh() {
        guard !isBusy else { return }
        readStatus()
    }

    func start(minutes: Int?) {
        guard Self.minuteOptions.contains(minutes) else { return }
        // 0 seconds tells the helper the session has no deadline.
        authorize("start \((minutes ?? 0) * 60)")
    }

    func stop() {
        authorize("stop")
    }

    private func readStatus() {
        defer { updateTimer() }
        let path = Self.directory + "/active"
        do {
            let contents = try String(contentsOfFile: path, encoding: .utf8)
            guard let seconds = contents.split(whereSeparator: \.isWhitespace).first.flatMap({ TimeInterval($0) }),
                  seconds.isFinite, seconds >= 0 else {
                status = .unavailable("The Doorstopper recovery record could not be read.")
                return
            }
            status = .on(until: seconds == 0 ? nil : Date(timeIntervalSince1970: seconds))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            status = Self.systemSleepDisabled() ? .disabledElsewhere : .off
        } catch {
            status = .unavailable("Could not read the Doorstopper recovery record.")
        }
    }

    /// Reads `SleepDisabled` from `pmset -g`; false if it cannot be read.
    private static func systemSleepDisabled() -> Bool {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .contains { line in
                let fields = line.split(whereSeparator: \.isWhitespace)
                return fields.count == 2 && fields[0] == "SleepDisabled" && fields[1] == "1"
            }
    }

    private func updateTimer() {
        if case .on = status {
            if timer == nil {
                timer = Timer.publish(every: 5, on: .main, in: .common)
                    .autoconnect()
                    .sink { [weak self] _ in self?.refresh() }
            }
        } else {
            timer = nil
        }
    }

    private func authorize(_ action: String) {
        guard !isBusy else { return }
        isBusy = true
        lastError = nil
        let command = Self.command(for: action)
        Task { [weak self] in
            let error = await Task.detached(priority: .userInitiated) {
                Self.execute(command)
            }.value
            guard let self else { return }
            self.lastError = error.map(Self.readable)
            self.isBusy = false
            self.readStatus()
        }
    }

    /// Strips osascript's "7:79: execution error: … (1)" wrapping from a helper error.
    private static func readable(_ message: String) -> String {
        var text = message
        if let range = text.range(of: #"^\d+:\d+: execution error: "#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        if let range = text.range(of: #" \(-?\d+\)$"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text
    }

    private nonisolated static func execute(_ command: String) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", """
            on run argv
                do shell script (item 1 of argv) with administrator privileges
            end run
            """, command]
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return nil }
            let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if message.hasSuffix("(-128)") { return nil }
            return message.isEmpty ? "The Doorstopper command failed." : message
        } catch {
            return "Could not request administrator authorization: \(error.localizedDescription)"
        }
    }

    private static let directory = "/private/var/db/com.awakemenu.doorstopper"

    private static func command(for action: String) -> String {
        let setup = """
            set -eu
            umask 022
            directory=\(directory)
            if [ ! -e "$directory" ]; then
                /bin/mkdir -m 755 "$directory" 2>/dev/null || [ -d "$directory" ]
            fi
            if [ ! -d "$directory" ] || [ -L "$directory" ] || [ "$(/usr/bin/stat -f '%u:%g:%Lp' "$directory")" != 0:0:755 ]; then
                /bin/echo "Doorstopper recovery directory has unexpected ownership or permissions." >&2
                exit 1
            fi
            exec /usr/bin/lockf -kt 10 "$directory/lock" /bin/sh -s -- \(action) <<'AWAKE_MENU_ROOT'
            \(worker)
            AWAKE_MENU_ROOT
            """
        // AppleScript's shell receives a fixed program. The only variable data is
        // a duration from the supported menu options.
        return "/bin/sh -c " + shellQuote(setup)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static let watchScript = #"""
        set -eu
        export LC_ALL=C
        umask 022
        directory=/private/var/db/com.awakemenu.doorstopper
        label=com.awakemenu.doorstopper
        target="system/$label"
        daemon="/Library/LaunchDaemons/$label.plist"
        state="$directory/active"
        worker="$directory/watch.sh"

        fail() {
            /bin/echo "$*" >&2
            exit 1
        }

        boot_id() {
            /usr/sbin/sysctl -n kern.bootsessionuuid
        }

        sleep_disabled() {
            # Some Macs leave SleepDisabled out of the output until it has been set once.
            /usr/bin/pmset -g | /usr/bin/awk '
                NF { seen = 1 }
                $1 == "SleepDisabled" { found = 1; value = $2 }
                END {
                    if (!found) { if (seen) print 0 }
                    else if (value == "0" || value == "1") print value
                }
            '
        }

        low_battery() {
            /usr/bin/pmset -g batt | /usr/bin/awk '
                /Battery Power/ { battery = 1 }
                battery && /[0-9]+%/ {
                    match($0, /[0-9]+%/)
                    if (substr($0, RSTART, RLENGTH - 1) + 0 <= 20) low = 1
                }
                END { exit !low }
            '
        }

        restore() {
            /usr/bin/pmset -a disablesleep 0 || fail "Could not restore normal sleep. Doorstopper will retry."
            [ "$(sleep_disabled)" = 0 ] || fail "Could not verify normal sleep. Doorstopper will retry."
            /bin/rm -f "$state"
        }

        watch() {
            [ -f "$state" ] || return 0
            if ! read -r until started_on < "$state"; then
                restore
                return
            fi
            case "$until" in
                ''|*[!0-9]*) restore; return ;;
            esac
            if [ "$(boot_id)" != "$started_on" ] || { [ "$until" -ne 0 ] && [ "$(/bin/date +%s)" -ge "$until" ]; } || low_battery; then
                restore
            elif [ "$(sleep_disabled)" = 0 ]; then
                /bin/rm -f "$state"
            fi
        }
        """#

    private static let worker = #"""
        \#(watchScript)

        install_daemon() {
            # Admin operations and the watcher share an advisory lock. The
            # installed daemon only needs the watch path and this fixed mode.
            temporary=$(/usr/bin/mktemp "$directory/watch.XXXXXX")
            /bin/cat > "$temporary" <<'AWAKE_MENU_WATCH'
        #!/bin/sh
        \#(watchScript)
        if [ "${1-}" = monitor ]; then
            while [ -f "$state" ]; do
                # A start or stop holds the lock while it works: wait for the next
                # round instead of exiting, which launchd would throttle for 15 s.
                /usr/bin/lockf -kt 10 "$directory/lock" /bin/sh "$worker" check || true
                [ -f "$state" ] || break
                /bin/sleep 15
            done
        else
            watch
        fi
        AWAKE_MENU_WATCH
            /usr/sbin/chown 0:0 "$temporary"
            /bin/chmod 644 "$temporary"
            /bin/mv -f "$temporary" "$worker"
            temporary=$(/usr/bin/mktemp "/Library/LaunchDaemons/.$label.XXXXXX")
            /bin/cat > "$temporary" <<PLIST
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>$label</string>
            <key>ProgramArguments</key>
            <array>
                <string>/bin/sh</string><string>$worker</string><string>monitor</string>
            </array>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key>
            <dict>
                <key>PathState</key>
                <dict><key>$state</key><true/></dict>
            </dict>
            <key>ThrottleInterval</key><integer>15</integer>
        </dict>
        </plist>
        PLIST
            /usr/bin/plutil -lint "$temporary" >/dev/null
            /usr/sbin/chown 0:0 "$temporary"
            /bin/chmod 644 "$temporary"
            /bin/mv -f "$temporary" "$daemon"
            if ! /bin/launchctl print "$target" >/dev/null 2>&1; then
                /bin/launchctl bootstrap system "$daemon" || fail "Could not load Doorstopper's sleep restoration service."
            fi
            /bin/launchctl print "$target" >/dev/null 2>&1 || fail "Could not verify Doorstopper's sleep restoration service."
        }

        case "${1-}" in
            start)
                # Starting again while active only changes the deadline, and starting
                # while sleep is disabled elsewhere takes that over: Stop restores sleep.
                watch
                if low_battery; then fail "Plug in your Mac or charge it above 20% first."; fi
                case "${2-}" in
                    0|1800|3600|7200|14400) ;;
                    *) fail "Unsupported Doorstopper duration." ;;
                esac
                current_boot=$(boot_id) || fail "Cannot identify this boot session."
                [ -n "$current_boot" ] || fail "Cannot identify this boot session."
                install_daemon
                temporary=$(/usr/bin/mktemp "$directory/active.XXXXXX")
                /bin/chmod 644 "$temporary"
                until=0
                [ "$2" = 0 ] || until=$(( $(/bin/date +%s) + $2 ))
                /usr/bin/printf '%s %s\n' "$until" "$current_boot" > "$temporary"
                # launchd starts the loaded helper once the state file exists
                # (KeepAlive PathState); a running helper picks it up on its next
                # check. No kickstart: it waited on the helper, which waited on this lock.
                /bin/mv -f "$temporary" "$state"
                if ! /usr/bin/pmset -a disablesleep 1 || [ "$(sleep_disabled)" != 1 ]; then
                    restore
                    fail "macOS did not confirm that system sleep was disabled."
                fi
                ;;
            stop)
                restore
                ;;
            *) fail "Unsupported Doorstopper action." ;;
        esac
        """#
}
