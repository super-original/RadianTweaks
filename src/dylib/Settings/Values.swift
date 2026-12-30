// Reads and writes Radian's Swift values by property name.
//
// Swift keeps every type's property names, types and offsets in the binary. Going through
// those means a property that moves between versions is still found, and one that's gone or
// has a new type is noticed before anything is written.
import Foundation

struct Field {
    let name: String
    let type: Any.Type
    let offset: Int
}

/// Types with an empty value: nil, [], [:].
protocol Emptiable { init() }
extension Optional: Emptiable { init() { self = nil } }
extension Array: Emptiable {}
extension Dictionary: Emptiable {}
extension Set: Emptiable {}

enum Layout {
    private static func pointer(_ type: Any.Type) -> UnsafeRawPointer { unsafeBitCast(type, to: UnsafeRawPointer.self) }

    private static func relative(_ address: UnsafeRawPointer) -> UnsafeRawPointer? {
        let offset = address.loadUnaligned(as: Int32.self)
        return offset == 0 ? nil : address + Int(offset)
    }

    /// Names and types from a type's descriptor. The type is nil for enum cases without a value.
    private static func records(_ descriptor: UnsafeRawPointer) -> [(name: String, type: Any.Type?)] {
        guard let fields = relative(descriptor + 16) else { return [] }
        let size = Int(fields.load(fromByteOffset: 10, as: UInt16.self)), count = Int(fields.load(fromByteOffset: 12, as: UInt32.self))
        return (0..<count).map { index in
            let record = fields + 16 + index * size
            let name = relative(record + 8).map { String(cString: $0.assumingMemoryBound(to: CChar.self)) } ?? ""
            guard let mangled = relative(record + 4) else { return (name, nil) }
            // References to other types are embedded in the name, and can contain zero bytes.
            var length = 0
            while case let byte = mangled.load(fromByteOffset: length, as: UInt8.self), byte != 0 {
                length += byte <= 0x17 ? 5 : byte <= 0x1F ? 9 : 1
            }
            return (name, swift_getTypeByMangledNameInContext(mangled, length, descriptor, nil).map { unsafeBitCast($0, to: Any.Type.self) })
        }
    }

    private static var known: [ObjectIdentifier: [Field]] = [:]  // looking them up takes a while

    /// Stored properties of a struct. Empty for anything else.
    static func fields(ofStruct type: Any.Type) -> [Field] {
        if let fields = known[ObjectIdentifier(type)] { return fields }
        let fields = read(fieldsOf: type)
        known[ObjectIdentifier(type)] = fields
        return fields
    }

    private static func read(fieldsOf type: Any.Type) -> [Field] {
        let metadata = pointer(type)
        guard metadata.load(as: Int.self) == 0x200 else { return [] }
        let descriptor = metadata.load(fromByteOffset: 8, as: UnsafeRawPointer.self)
        let offsets = metadata + Int(descriptor.load(fromByteOffset: 24, as: UInt32.self)) * 8
        return records(descriptor).enumerated().compactMap { index, record in
            record.type.map { Field(name: record.name, type: $0, offset: Int(offsets.load(fromByteOffset: index * 4, as: UInt32.self))) }
        }
    }

    /// Properties declared by one of Radian's classes, without inherited ones. Nil if any can't be read.
    static func fields(ofClass owner: AnyClass) -> [Field]? {
        let descriptor = pointer(owner).load(fromByteOffset: 64, as: UnsafeRawPointer.self)
        var fields: [Field] = []
        for record in records(descriptor) {
            guard let type = record.type, let ivar = class_getInstanceVariable(owner, record.name) else { return nil }
            fields.append(Field(name: record.name, type: type, offset: ivar_getOffset(ivar)))
        }
        return fields
    }

    /// The type of one property, whether or not the class's others can be read.
    static func type(of name: String, in owner: AnyClass) -> Any.Type? {
        guard class_getInstanceVariable(owner, name) != nil else { return nil }
        return records(pointer(owner).load(fromByteOffset: 64, as: UnsafeRawPointer.self)).first { $0.name == name }?.type
    }

    /// What a function returns, if it's one that takes nothing.
    static func result(ofFunctionWithoutParameters type: Any.Type) -> Any.Type? {
        let metadata = pointer(type)
        guard metadata.load(as: Int.self) == 0x302, metadata.load(fromByteOffset: 8, as: Int.self) & 0xFFFF == 0 else { return nil }
        return metadata.load(fromByteOffset: 16, as: Any.Type.self)
    }

    static func size(of type: Any.Type) -> Int {
        func size<T>(_: T.Type) -> Int { MemoryLayout<T>.size }
        return _openExistential(type, do: size)
    }

    private static var knownCases: [ObjectIdentifier: [(name: String, type: Any.Type?)]] = [:]

    /// An enum's cases in the order of their numbers, with the type of the value for those that have one. Empty for anything else.
    static func cases(of type: Any.Type) -> [(name: String, type: Any.Type?)] {
        if let cases = knownCases[ObjectIdentifier(type)] { return cases }
        let metadata = pointer(type)
        let cases = metadata.load(as: Int.self) == 0x201 ? records(metadata.load(fromByteOffset: 8, as: UnsafeRawPointer.self)) : []
        knownCases[ObjectIdentifier(type)] = cases
        return cases
    }

    static func enumCase(_ name: String, of type: Any.Type) -> (tag: UInt32, type: Any.Type?)? {
        let cases = cases(of: type)
        return cases.firstIndex { $0.name == name }.map { (UInt32($0), cases[$0].type) }
    }

    // Every type has a table of functions, and those of enums end with the three for their cases.
    private static func enumFunction<T>(_ index: Int, of type: Any.Type, as: T.Type) -> T {
        (pointer(type) - 8).load(as: UnsafeRawPointer.self).load(fromByteOffset: index * 8, as: T.self)
    }

    static func tag(of memory: UnsafeRawPointer, type: Any.Type) -> UInt32 {
        typealias Get = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> UInt32
        return enumFunction(11, of: type, as: Get.self)(memory, pointer(type))
    }

    /// Leaves only the case's value in the memory.
    static func removeTag(of memory: UnsafeMutableRawPointer, type: Any.Type) {
        typealias Project = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void
        enumFunction(12, of: type, as: Project.self)(memory, pointer(type))
    }

    /// Marks memory that already holds a case's value as being that case.
    static func setTag(_ tag: UInt32, of memory: UnsafeMutableRawPointer, type: Any.Type) {
        typealias Inject = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafeRawPointer) -> Void
        enumFunction(13, of: type, as: Inject.self)(memory, tag, pointer(type))
    }

    static func element(_ index: Int, ofTuple type: Any.Type) -> (type: Any.Type, offset: Int)? {
        let metadata = pointer(type)
        guard metadata.load(as: Int.self) == 0x301, index < metadata.load(fromByteOffset: 8, as: Int.self) else { return nil }
        let element = metadata + 24 + index * 16
        return (element.load(as: Any.Type.self), element.load(fromByteOffset: 8, as: Int.self))
    }

    static func wrapped(_ type: Any.Type) -> Any.Type? {
        let metadata = pointer(type)
        return metadata.load(as: Int.self) == 0x202 ? metadata.load(fromByteOffset: 16, as: Any.Type.self) : nil
    }

    static func element(_ type: Any.Type) -> Any.Type? { (type as? any ArrayType.Type)?.element }
}

private protocol ArrayType { static var element: Any.Type { get } }
extension Array: ArrayType { static var element: Any.Type { Element.self } }

/// One of Radian's values, or a place in memory that holds one.
final class Value {
    let type: Any.Type
    let memory: UnsafeMutableRawPointer
    private let owner: AnyObject?  // keeps the memory alive; nil when it's this value's own

    /// The value in place, inside an object or a larger value.
    init(_ type: Any.Type, at memory: UnsafeMutableRawPointer, in owner: AnyObject) {
        (self.type, self.memory, self.owner) = (type, memory, owner)
    }

    /// Takes over a value and its memory.
    private init(taking memory: UnsafeMutableRawPointer, _ type: Any.Type) { (self.type, self.memory, owner) = (type, memory, nil) }

    init(copying other: Value) {
        func copy<T>(_: T.Type) -> UnsafeMutableRawPointer {
            let new = UnsafeMutablePointer<T>.allocate(capacity: 1)
            new.initialize(to: other.memory.assumingMemoryBound(to: T.self).pointee)
            return UnsafeMutableRawPointer(new)
        }
        (type, memory, owner) = (other.type, _openExistential(other.type, do: copy), nil)
    }

    /// A property of one of Radian's objects.
    convenience init?(_ object: AnyObject, _ name: String) {
        guard let field = Layout.fields(ofClass: Swift.type(of: object))?.first(where: { $0.name == name }) else { return nil }
        self.init(field.type, at: Unmanaged.passUnretained(object).toOpaque() + field.offset, in: object)
    }

    deinit {
        guard owner == nil else { return }
        func destroy<T>(_: T.Type) {
            let pointer = memory.assumingMemoryBound(to: T.self)
            pointer.deinitialize(count: 1)
            pointer.deallocate()
        }
        _openExistential(type, do: destroy)
    }

    subscript(name: String) -> Value? {
        Layout.fields(ofStruct: type).first { $0.name == name }.map { Value($0.type, at: memory + $0.offset, in: self) }
    }

    /// What an optional holds, or nil.
    var unwrapped: Value? {
        guard let wrapped = Layout.wrapped(type) else { return nil }
        func read<T>(_: T.Type) -> Value? {
            memory.assumingMemoryBound(to: T?.self).pointee.map { value in
                withUnsafePointer(to: value) { Value(copying: Value(T.self, at: UnsafeMutableRawPointer(mutating: $0), in: self)) }
            }
        }
        return _openExistential(wrapped, do: read)
    }

    func get<T>(_: T.Type = T.self) -> T? { type == T.self ? memory.assumingMemoryBound(to: T.self).pointee : nil }

    func set<T>(_ value: T) {
        precondition(type == T.self)
        memory.assumingMemoryBound(to: T.self).pointee = value
    }

    func set(_ value: Value) {
        precondition(type == value.type)
        func assign<T>(_: T.Type) { memory.assumingMemoryBound(to: T.self).pointee = value.memory.assumingMemoryBound(to: T.self).pointee }
        _openExistential(type, do: assign)
    }

    /// Sets nil, [] or [:]. Leaves other types alone.
    func clear() {
        func clear<E: Emptiable>(_: E.Type) { memory.assumingMemoryBound(to: E.self).pointee = E() }
        if let type = type as? any Emptiable.Type { clear(type) }
    }

    /// Sets an array of Radian's own type.
    func set(elements: [Value]) {
        func assign<T>(_: T.Type) {
            memory.assumingMemoryBound(to: [T].self).pointee = elements.map { $0.memory.assumingMemoryBound(to: T.self).pointee }
        }
        if let element = Layout.element(type) { _openExistential(element, do: assign) }
    }

    var elements: [Value] {
        func read<T>(_: T.Type) -> [Value] {
            memory.assumingMemoryBound(to: [T].self).pointee.map { element in
                withUnsafePointer(to: element) { Value(copying: Value(T.self, at: UnsafeMutableRawPointer(mutating: $0), in: self)) }
            }
        }
        return Layout.element(type).map { _openExistential($0, do: read) } ?? []
    }

    /// Sets an enum, or an optional one, to a case with a value. T must be laid out like that value.
    func set<T>(case name: String, _ value: T) {
        let type = Layout.wrapped(self.type) ?? self.type
        guard let (tag, _) = Layout.enumCase(name, of: type) else { return }
        func assign<E>(_: E.Type) {
            let new = UnsafeMutablePointer<E>.allocate(capacity: 1)
            // Radian may compare bytes that this case doesn't use.
            memset(new, 0, MemoryLayout<E>.size)
            UnsafeMutableRawPointer(new).initializeMemory(as: T.self, to: value)
            Layout.setTag(tag, of: new, type: E.self)
            if self.type == E.self { memory.assumingMemoryBound(to: E.self).pointee = new.move() }
            else { memory.assumingMemoryBound(to: E?.self).pointee = new.move() }
            new.deallocate()
        }
        _openExistential(type, do: assign)
    }

    /// Sets an enum to a case without a value.
    func set(case name: String) {
        guard let (tag, value) = Layout.enumCase(name, of: type), value == nil else { return }
        func assign<E>(_: E.Type) {
            let new = UnsafeMutablePointer<E>.allocate(capacity: 1)
            memset(new, 0, MemoryLayout<E>.size)
            Layout.setTag(tag, of: new, type: E.self)
            memory.assumingMemoryBound(to: E.self).pointee = new.move()
            new.deallocate()
        }
        _openExistential(type, do: assign)
    }

    /// The name of an enum's case.
    var caseName: String? {
        let cases = Layout.cases(of: type)
        return cases.isEmpty ? nil : cases[Int(Layout.tag(of: memory, type: type))].name
    }

    /// What an enum holds, if it's this case.
    subscript(case name: String) -> Value? {
        guard caseName == name, let value = Layout.enumCase(name, of: type)?.type else { return nil }
        func copy<E>(_: E.Type) -> Value {
            let new = UnsafeMutablePointer<E>.allocate(capacity: 1)
            new.initialize(to: memory.assumingMemoryBound(to: E.self).pointee)
            Layout.removeTag(of: new, type: E.self)
            return Value(taking: new, value)
        }
        return _openExistential(type, do: copy)
    }

    /// Part of a tuple.
    subscript(index: Int) -> Value? { Layout.element(index, ofTuple: type).map { Value($0.type, at: memory + $0.offset, in: self) } }
}

extension Value {
    /// Put an edited copy of a case's payload back without assuming its layout.
    func replace(_ name: String, with payload: Value) {
        guard Layout.enumCase(name, of: type)?.type == payload.type else { return }
        func replace<T>(_: T.Type) { set(case: name, payload.memory.assumingMemoryBound(to: T.self).pointee) }
        _openExistential(payload.type, do: replace)
    }
}
