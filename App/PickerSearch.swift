import SwiftUI
import UIKit

// Keep search in the panel's layout, including in a narrow iPad popover.
extension View {
    func pickerSearch(_ prompt:String,text:Binding<String>) -> some View {
        safeAreaInset(edge:.top,spacing:0) {
            PickerSearch(prompt:prompt,text:text)
                .frame(height:52)
                .padding(.horizontal,8)
                .background(Color(uiColor:.systemGroupedBackground))
        }
    }
}

private struct PickerSearch:UIViewRepresentable {
    let prompt:String
    @Binding var text:String

    final class Coordinator:NSObject,UISearchBarDelegate {
        var text:Binding<String>
        init(_ text:Binding<String>) { self.text = text }
        func searchBar(_ searchBar:UISearchBar,textDidChange searchText:String) {
            text.wrappedValue = searchText
        }
        func searchBarSearchButtonClicked(_ searchBar:UISearchBar) {
            searchBar.resignFirstResponder()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator($text) }
    func makeUIView(context:Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.searchTextField.adjustsFontForContentSizeCategory = true
        bar.delegate = context.coordinator
        return bar
    }
    func updateUIView(_ bar:UISearchBar,context:Context) {
        context.coordinator.text = $text
        bar.placeholder = prompt
        bar.searchTextField.accessibilityLabel = prompt
        if bar.text != text && bar.searchTextField.markedTextRange == nil { bar.text = text }
    }
}
