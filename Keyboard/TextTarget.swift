import UIKit

/// The text field the keys type into: the real one through the keyboard's document proxy, or a
/// stand-in on the app's keyboard test page.
@MainActor
protocol TextTarget: AnyObject {
    var documentContextBeforeInput: String? { get }
    var keyboardType: UIKeyboardType { get }
    var autocorrectionType: UITextAutocorrectionType { get }
    var autocapitalizationType: UITextAutocapitalizationType { get }
    func insertText(_ text: String)
    func deleteBackward()
    func adjustTextPosition(byCharacterOffset offset: Int)
}

/// The host app's text field, through UIInputViewController's document proxy.
@MainActor
final class ProxyTarget: TextTarget {
    private weak var controller: UIInputViewController?

    init(controller: UIInputViewController) {
        self.controller = controller
    }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    var documentContextBeforeInput: String? { proxy?.documentContextBeforeInput }
    var keyboardType: UIKeyboardType { proxy?.keyboardType ?? .default }
    var autocorrectionType: UITextAutocorrectionType { proxy?.autocorrectionType ?? .default }
    var autocapitalizationType: UITextAutocapitalizationType { proxy?.autocapitalizationType ?? .sentences }
    func insertText(_ text: String) { proxy?.insertText(text) }
    func deleteBackward() { proxy?.deleteBackward() }
    func adjustTextPosition(byCharacterOffset offset: Int) { proxy?.adjustTextPosition(byCharacterOffset: offset) }
}

/// A plain string with the cursor at the end, for the test page.
@MainActor
final class StringTarget: ObservableObject, TextTarget {
    @Published var text = ""

    var documentContextBeforeInput: String? { text }
    var keyboardType: UIKeyboardType = .default
    var autocorrectionType: UITextAutocorrectionType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    func insertText(_ s: String) { text += s }
    func deleteBackward() { if !text.isEmpty { text.removeLast() } }
    /// The cursor can't move in a plain string; the test page reads how far it was asked to.
    var cursorOffset = 0
    func adjustTextPosition(byCharacterOffset offset: Int) { cursorOffset += offset }
}
