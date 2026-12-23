import Foundation
import JavaScriptCore
import SoniqueDSP

/// Converts between `CommandValue` and JavaScript values. Runs on the script thread only.
enum JSConversion {
    private static let maxDepth = 64

    /// JavaScript → `CommandValue`. `undefined` and functions become `.null`; typed arrays
    /// become arrays of numbers; dates become ISO-8601 strings.
    static func commandValue(_ value: JSValue?, depth: Int = 0) -> CommandValue {
        guard let value, depth < maxDepth, !value.isUndefined, !value.isNull else { return .null }
        if value.isBoolean { return .bool(value.toBool()) }
        if value.isNumber { return .number(value.toDouble()) }
        if value.isString { return .string(value.toString() ?? "") }
        guard let context = value.context, let ctx = context.jsGlobalContextRef else { return .null }
        if let floats = float32Array(value) { return .array(floats.map { .number(Double($0)) }) }
        var exception: JSValueRef?
        if JSValueGetTypedArrayType(ctx, value.jsValueRef, &exception) != kJSTypedArrayTypeNone,
           let converted = context.objectForKeyedSubscript("Array")?.invokeMethod("from", withArguments: [value]) {
            return commandValue(converted, depth: depth + 1)
        }
        if value.isArray {
            let count = Int(value.forProperty("length")?.toInt32() ?? 0)
            return .array((0..<count).map { commandValue(value.atIndex($0), depth: depth + 1) })
        }
        if value.isDate, let date = value.toDate() { return .string(date.ISO8601Format()) }
        guard value.isObject, let object = JSValueToObject(ctx, value.jsValueRef, &exception) else { return .null }
        if JSObjectIsFunction(ctx, object) { return .null }
        let names = JSObjectCopyPropertyNames(ctx, object)
        defer { JSPropertyNameArrayRelease(names) }
        var result = [String: CommandValue]()
        for i in 0..<JSPropertyNameArrayGetCount(names) {
            guard let name = JSPropertyNameArrayGetNameAtIndex(names, i) else { continue }
            let key = JSStringCopyCFString(kCFAllocatorDefault, name) as String
            result[key] = commandValue(value.forProperty(key), depth: depth + 1)
        }
        return .object(result)
    }

    /// `CommandValue` → JavaScript.
    static func jsValue(_ value: CommandValue, in context: JSContext) -> JSValue {
        switch value {
        case let .number(d): return JSValue(double: d, in: context)
        case let .string(s): return JSValue(object: s as NSString, in: context)
        case let .bool(b): return JSValue(bool: b, in: context)
        case .null: return JSValue(nullIn: context)
        case let .array(items):
            let array = JSValue(newArrayIn: context) ?? JSValue(nullIn: context)
            for (i, item) in items.enumerated() { array?.setValue(jsValue(item, in: context), at: i) }
            return array ?? JSValue(nullIn: context)
        case let .object(members):
            guard let object = JSValue(newObjectIn: context) else { return JSValue(nullIn: context) }
            for key in members.keys.sorted() {
                if let v = members[key] { object.setValue(jsValue(v, in: context), forProperty: key) }
            }
            return object
        }
    }

    /// A copy of a `Float32Array`'s contents (one memcpy), or nil for any other value.
    static func float32Array(_ value: JSValue) -> [Float]? {
        guard let ctx = value.context?.jsGlobalContextRef else { return nil }
        var exception: JSValueRef?
        guard JSValueGetTypedArrayType(ctx, value.jsValueRef, &exception) == kJSTypedArrayTypeFloat32Array,
              let object = JSValueToObject(ctx, value.jsValueRef, &exception) else { return nil }
        let count = JSObjectGetTypedArrayLength(ctx, object, &exception)
        let offset = JSObjectGetTypedArrayByteOffset(ctx, object, &exception)
        guard count > 0 else { return [] }
        guard let bytes = JSObjectGetTypedArrayBytesPtr(ctx, object, &exception) else { return nil }
        let start = (bytes + offset).assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: start, count: count))
    }

    /// A new `Float32Array` that owns a copy of `samples` (no per-element conversion).
    static func makeFloat32Array(_ samples: [Float], in context: JSContext) -> JSValue? {
        guard let ctx = context.jsGlobalContextRef else { return nil }
        let byteCount = samples.count * MemoryLayout<Float>.stride
        let storage = UnsafeMutableRawPointer.allocate(byteCount: max(byteCount, MemoryLayout<Float>.stride), alignment: 16)
        samples.withUnsafeBytes { storage.copyMemory(from: $0.base, byteCount: byteCount) }
        var exception: JSValueRef?
        let deallocate: JSTypedArrayBytesDeallocator = { bytes, _ in bytes?.deallocate() }
        guard let object = JSObjectMakeTypedArrayWithBytesNoCopy(ctx, kJSTypedArrayTypeFloat32Array, storage, byteCount, deallocate, nil, &exception) else {
            storage.deallocate()
            return nil
        }
        return JSValue(jsValueRef: object, in: context)
    }

    /// Builds a `ScriptError` from a JavaScript exception value.
    static func scriptError(_ exception: JSValue, sourceURL: String, kind: ScriptError.Kind = .exception) -> ScriptError {
        let message = exception.toString() ?? "Unknown error"
        let stack = exception.forProperty("stack").flatMap { $0.isString ? $0.toString() : nil }
        var line: Int?
        var column: Int?
        if let stack, let loc = ScriptError.location(in: stack, sourceURL: sourceURL) {
            line = loc.line
            column = loc.column
        } else if exception.forProperty("sourceURL")?.toString() == sourceURL || kind == .syntax {
            if let l = exception.forProperty("line"), l.isNumber { line = Int(l.toInt32()) }
            if let c = exception.forProperty("column"), c.isNumber { column = Int(c.toInt32()) }
        }
        return ScriptError(kind: kind, message: message, line: line, column: column, stack: stack)
    }
}
