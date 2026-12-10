import Foundation

guard CommandLine.arguments.count == 3 else {
    fputs("usage: pack-icns.swift input.iconset output.icns\n", stderr)
    exit(2)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])

func bigEndianUInt32(_ value: Int) -> Data {
    let number = UInt32(value)
    return Data([
        UInt8((number >> 24) & 0xff),
        UInt8((number >> 16) & 0xff),
        UInt8((number >> 8) & 0xff),
        UInt8(number & 0xff)
    ])
}

let entries: [(type: String, file: String)] = [
    ("icp4", "icon_16x16.png"),
    ("icp5", "icon_32x32.png"),
    ("ic07", "icon_128x128.png"),
    ("ic08", "icon_256x256.png"),
    ("ic09", "icon_512x512.png"),
    ("ic10", "icon_512x512@2x.png"),
    ("ic11", "icon_16x16@2x.png"),
    ("ic12", "icon_32x32@2x.png"),
    ("ic13", "icon_128x128@2x.png"),
    ("ic14", "icon_256x256@2x.png")
]

var output = Data("icns".utf8)
output.append(bigEndianUInt32(0))
for entry in entries {
    let imageURL = iconsetURL.appendingPathComponent(entry.file)
    let image = try Data(contentsOf: imageURL)
    output.append(Data(entry.type.utf8))
    output.append(bigEndianUInt32(image.count + 8))
    output.append(image)
}

output.replaceSubrange(4..<8, with: bigEndianUInt32(output.count))
try output.write(to: outputURL, options: .atomic)
