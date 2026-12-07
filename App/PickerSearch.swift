import SwiftUI
import GameController

extension View {
    func pickerSearch(_ prompt:String,text:Binding<String>) -> some View {
        modifier(PickerSearch(prompt:prompt,text:text))
    }
}
private struct PickerSearch:ViewModifier {
    let prompt:String
    @Binding var text:String
    @State private var searching = false
    func body(content:Content) -> some View {
        content.searchable(text:$text,isPresented:$searching,placement:.navigationBarDrawer(displayMode:.always),prompt:Text(prompt))
            .onAppear { if GCKeyboard.coalesced != nil { searching = true } }
            .onKeyPress(.escape) {
                guard searching else { return .ignored }
                searching = false; return .handled
            }
    }
}
