import Foundation

// Keep the catalog searchable without expanding all the artwork.
let input = URL(fileURLWithPath: CommandLine.arguments[1])
func read<T: Decodable>(_ file: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: input.appendingPathComponent(file)))
}
func packed<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(value)
    return try (data as NSData).compressed(using: .zlib) as Data
}
let icons: [String:String] = try read("stroke.json")
let groups: [String:Int] = try read("groups.json")
let names = icons.keys.sorted()
let pageSize = 64
var pages = [try packed(Dictionary(uniqueKeysWithValues: names.map { ($0, groups[$0] ?? 1) }))]
for i in stride(from: 0, to: names.count, by: pageSize) {
    pages.append(try packed(names[i...].prefix(pageSize).map { icons[$0]! }))
}
let output = try PropertyListSerialization.data(fromPropertyList: pages, format: .binary, options: 0)
try output.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
