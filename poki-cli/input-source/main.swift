import Carbon
import Foundation

func inputSourceID(_ source: TISInputSource) -> String? {
    guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
        return nil
    }
    return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
}

func currentSourceID() -> String? {
    guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
        return nil
    }
    return inputSourceID(current)
}

func selectByID(_ targetID: String) -> Bool {
    let filter: NSDictionary = [kTISPropertyInputSourceID as String: targetID]
    guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
          let match = list.first
    else {
        return false
    }
    return TISSelectInputSource(match) == noErr
}

func selectFirstASCIICapable() -> String? {
    guard let list = TISCreateASCIICapableInputSourceList()?.takeRetainedValue() as? [TISInputSource] else {
        return nil
    }
    for source in list {
        if let id = inputSourceID(source),
           TISSelectInputSource(source) == noErr {
            return id
        }
    }
    return nil
}

let args = CommandLine.arguments
let command = args.count >= 2 ? args[1] : "get"

switch command {
case "get":
    if let id = currentSourceID() {
        print(id)
        exit(0)
    }
    fputs("Failed to read current input source\n", stderr)
    exit(1)
case "select-ascii":
    let previous = currentSourceID() ?? ""
    guard let selected = selectFirstASCIICapable() else {
        fputs("Failed to select an ASCII-capable input source\n", stderr)
        exit(1)
    }
    print("\(previous)\t\(selected)")
    exit(0)
case "select":
    guard args.count >= 3 else {
        fputs("Usage: input-source select <input-source-id>\n", stderr)
        exit(1)
    }
    if selectByID(args[2]) {
        print(args[2])
        exit(0)
    }
    fputs("Failed to select input source \(args[2])\n", stderr)
    exit(1)
default:
    fputs("Usage: input-source [get|select-ascii|select <id>]\n", stderr)
    exit(1)
}
