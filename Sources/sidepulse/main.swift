import Foundation
import SidePulseCore

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "hook-log" {
    exit(HookRuntime.runFromProcess(arguments: args))
}
fputs("This helper receives local agent events. Manage hooks in NotchPulse.\n", stderr)
exit(2)
