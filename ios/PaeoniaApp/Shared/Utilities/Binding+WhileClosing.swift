import SwiftUI

extension Binding {
    /// For a view that shows while `value` is set, such as a sheet or a window that slides away. The
    /// value is nil as soon as it starts to leave, while the view still reads it. It then keeps
    /// `shown`, and what it sets is ignored. SwiftUI's own `Binding(_:)` crashes the app there.
    init(_ value: Binding<Value?>, whileClosing shown: Value) {
        self.init {
            value.wrappedValue ?? shown
        } set: { changed in
            if value.wrappedValue != nil { value.wrappedValue = changed }
        }
    }
}
