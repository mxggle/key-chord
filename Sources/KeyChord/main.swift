import AppKit
import Foundation

@MainActor
private func runCommandLineMode(arguments: [String]) -> Int32? {
    guard arguments.count > 1 else {
        return nil
    }

    switch arguments[1] {
    case "--show-settings", "--diagnose-status-item", "--trace-status-item":
        return nil

    case "--version", "-v":
        FileHandle.standardOutput.write(Data("\(AppInfo.name) v\(AppInfo.version) (build \(AppInfo.buildNumber))\n".utf8))
        return 0

    case "--probe-hotkeys":
        do {
            let configuration = try ConfigurationStore().loadOrCreate()
            let manager = HotKeyManager()
            let registrations = manager.register(configuration.shortcuts)
            defer { manager.unregisterAll() }
            for registration in registrations {
                if let error = registration.error {
                    print("CONFLICT \(registration.shortcut.displayShortcut) \(registration.shortcut.name) OSStatus=\(error)")
                } else {
                    print("OK \(registration.shortcut.displayShortcut) \(registration.shortcut.name)")
                }
            }
            return registrations.contains(where: { $0.error != nil }) ? 1 : 0
        } catch {
            FileHandle.standardError.write(Data("Hot-key probe failed: \(error.localizedDescription)\n".utf8))
            return 1
        }

    case "--run-action":
        guard arguments.count > 2 else {
            FileHandle.standardError.write(
                Data("Usage: KeyChord --run-action ID [--config PATH] [--text TEXT] [--dry-run]\n".utf8)
            )
            return 2
        }
        let identifier = arguments[2]
        let isDryRun = arguments.contains("--dry-run")
        var providedText: String?
        if let textIndex = arguments.firstIndex(of: "--text"),
           arguments.index(after: textIndex) < arguments.endIndex {
            providedText = arguments[arguments.index(after: textIndex)]
        }
        var store: ConfigurationStore?
        if let configIndex = arguments.firstIndex(of: "--config"),
           arguments.index(after: configIndex) < arguments.endIndex {
            store = ConfigurationStore(
                fileURL: URL(fileURLWithPath: arguments[arguments.index(after: configIndex)])
            )
        }
        do {
            let configuration = try (store ?? ConfigurationStore()).loadOrCreate()
            guard let shortcut = configuration.shortcuts.first(where: { $0.id == identifier }) else {
                FileHandle.standardError.write(Data("No shortcut with ID \(identifier).\n".utf8))
                return 1
            }
            if let workflow = shortcut.workflow {
                // No window to ask in, so an `ask` step refuses rather than
                // guessing, and a wait sleeps in place — this process is about
                // to exit either way.
                let runner = WorkflowRunner(
                    prompt: UnavailableTextPrompt(),
                    schedule: WorkflowRunner.blockingScheduler
                )
                let report: WorkflowReport
                if isDryRun {
                    report = runner.plan(workflow, for: shortcut, providedText: providedText)
                } else {
                    var result: WorkflowReport?
                    runner.run(workflow, for: shortcut, providedText: providedText) {
                        result = $0
                    }
                    report = result ?? runner.plan(
                        workflow,
                        for: shortcut,
                        providedText: providedText
                    )
                }
                for (offset, line) in report.lines.enumerated() {
                    print("\(offset + 1). \(line)")
                }
                if let reason = report.stoppedReason {
                    FileHandle.standardError.write(Data("stopped: \(reason)\n".utf8))
                    return 1
                }
                return 0
            }
            guard let action = shortcut.sendTextAction else {
                FileHandle.standardError.write(
                    Data("\(identifier) is an application shortcut, not an action.\n".utf8)
                )
                return 1
            }
            let runner = ActionRunner()
            let delivery = runner.resolve(action, for: shortcut, providedText: providedText)
            switch delivery {
            case .url(let url):
                print("url \(url.absoluteString)")
            case .handOff(let bundleIdentifier, let text):
                print("handOff \(bundleIdentifier)")
                print(text)
            case .nothing(let reason):
                FileHandle.standardError.write(Data("nothing: \(reason)\n".utf8))
                return 1
            }
            // Resolving is always safe to print; only a real run opens anything,
            // and it acts on the delivery just printed rather than resolving again.
            if !isDryRun {
                runner.deliver(delivery, for: shortcut)
            }
            return 0
        } catch {
            FileHandle.standardError.write(
                Data("Could not run the action: \(error.localizedDescription)\n".utf8)
            )
            return 1
        }

    case "--self-test":
        let failures = SelfTest.run()
        if failures.isEmpty {
            FileHandle.standardOutput.write(Data("All self-tests passed.\n".utf8))
            return 0
        }
        for failure in failures {
            FileHandle.standardError.write(Data("FAIL: \(failure)\n".utf8))
        }
        return 1

    case "--print-default-config":
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(ConfigurationStore.defaultConfiguration)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            return 1
        }

    case "--validate-config":
        guard arguments.count == 3 else {
            FileHandle.standardError.write(Data("Usage: KeyChord --validate-config PATH\n".utf8))
            return 2
        }
        do {
            let store = ConfigurationStore(fileURL: URL(fileURLWithPath: arguments[2]))
            _ = try store.loadOrCreate()
            FileHandle.standardOutput.write(Data("Configuration is valid.\n".utf8))
            return 0
        } catch {
            FileHandle.standardError.write(Data("Invalid configuration: \(error.localizedDescription)\n".utf8))
            return 1
        }

    default:
        FileHandle.standardError.write(Data("Unknown option: \(arguments[1])\n".utf8))
        return 2
    }
}

if let exitCode = runCommandLineMode(arguments: CommandLine.arguments) {
    exit(exitCode)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
