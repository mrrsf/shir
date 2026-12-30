import SwiftUI

/// Same as SwiftUI's classic @State property wrapper. The newest SDK turned @State into a macro
/// that the Linux (xtool) toolchain can't expand, so we wrap the State type directly.
@propertyWrapper
struct LabState<Value>: DynamicProperty {
    private var box: SwiftUI.State<Value>
    init(wrappedValue: Value) { box = SwiftUI.State(initialValue: wrappedValue) }
    init() where Value: ExpressibleByNilLiteral { box = SwiftUI.State(initialValue: nil) }
    var wrappedValue: Value {
        get { box.wrappedValue }
        nonmutating set { box.wrappedValue = newValue }
    }
    var projectedValue: Binding<Value> { box.projectedValue }
}
