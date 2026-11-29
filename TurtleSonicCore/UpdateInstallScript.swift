//
//  UpdateInstallScript.swift
//  TurtleSonic
//
//  A running app can't replace its own bundle, so after the new version has been
//  downloaded, verified and staged in a temp folder, TurtleSonic writes this small shell
//  script, starts it, and quits. The script waits for the app to exit, swaps the staged
//  copy into place, and relaunches it. If anything goes wrong while swapping, the old
//  version is put back, and the old/new app is relaunched either way, so the user is
//  never left without the app.
//

import Foundation

nonisolated enum UpdateInstallScript {
    /// `openCommand` is a parameter only so tests can run the script without launching an app.
    static func make(
        parentPID: Int32,
        stagedApp: String,
        targetApp: String,
        workDirectory: String,
        openCommand: String = "/usr/bin/open"
    ) -> String {
        """
        #!/bin/bash
        # Written by TurtleSonic's updater. Waits for the app to quit, swaps in the new
        # version, relaunches, and cleans up. On a failed swap the old version is restored.
        PID=\(parentPID)
        STAGED=\(shellQuote(stagedApp))
        TARGET=\(shellQuote(targetApp))
        WORK=\(shellQuote(workDirectory))
        OPEN=\(shellQuote(openCommand))
        BACKUP="${TARGET}.previous"

        # Give the app up to 60 seconds to quit.
        for _ in $(seq 1 120); do
            kill -0 "$PID" 2>/dev/null || break
            sleep 0.5
        done
        if kill -0 "$PID" 2>/dev/null; then
            exit 1   # still running: change nothing
        fi

        OK=0
        rm -rf "$BACKUP"
        if mv "$TARGET" "$BACKUP"; then
            if /usr/bin/ditto "$STAGED" "$TARGET"; then
                OK=1
            else
                rm -rf "$TARGET"
                mv "$BACKUP" "$TARGET"
            fi
        fi
        if [ "$OK" = 1 ]; then
            rm -rf "$BACKUP" "$WORK"
        fi
        "$OPEN" "$TARGET"
        """
    }

    /// Wraps `text` in single quotes so the shell treats it literally, whatever it contains.
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
