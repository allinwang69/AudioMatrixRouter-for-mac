import Foundation

/// JSON-compatible metadata only. Audio preference exports use an explicit
/// prefix allowlist and exclude authentication fields before calling this.
func programRecordingJSONSafe(_ value: Any) -> Any {
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .optional {
        return mirror.children.first.map { programRecordingJSONSafe($0.value) } ?? NSNull()
    }
    if let date = value as? Date { return date.formatted(.iso8601) }
    if let data = value as? Data { return ["encoding": "base64", "value": data.base64EncodedString()] }
    if let number = value as? NSNumber { return number.doubleValue.isFinite ? number : NSNull() }
    if let string = value as? String { return string }
    if let object = value as? [String: Any] { return object.mapValues(programRecordingJSONSafe) }
    if let array = value as? [Any] { return array.map(programRecordingJSONSafe) }
    if value is NSNull { return NSNull() }
    return String(describing: value)
}
