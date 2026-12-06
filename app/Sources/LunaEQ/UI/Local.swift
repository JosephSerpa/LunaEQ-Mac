import SwiftUI

/// Estado local de una vista (equivale a @State).
/// En el SDK de macOS 27, @Local es un macro cuyo plugin solo viene con Xcode completo;
/// con las Command Line Tools no compila. Este envoltorio usa el tipo State directamente.
@propertyWrapper
struct Local<Value>: DynamicProperty {
    private let storage: SwiftUI.State<Value>

    init(wrappedValue: Value) {
        storage = SwiftUI.State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { storage.projectedValue }
}
