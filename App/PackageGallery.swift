import SwiftUI

struct PackageGallery: View {
    private enum Tab:Hashable { case discover, installed }
    private struct DetailsRoute:Hashable {
        let item:GalleryPackage?
        let source:String?
    }
    @ObservedObject var book:Notebook
    let close:() -> Void
    @StateObject private var catalog = PackageCatalog()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var tab = Tab.discover
    @State private var query = ""
    @State private var installedQuery = ""
    @State private var completedQuery:String?

    private var searchTerm:String? {
        tab == .discover ? query.trimmingCharacters(in:.whitespacesAndNewlines) : nil
    }

    var body: some View {
        VStack(spacing:0) {
            if typeSize.isAccessibilitySize {
                tabPicker.pickerStyle(.menu).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal)
            } else {
                tabPicker.pickerStyle(.segmented).padding(.horizontal,20)
            }
            List {
                if let operation = book.packageOperation {
                    ProgressView {
                        VStack(alignment:.leading) {
                            Text("Changing package…")
                            Text(verbatim:GalleryPackage.npmIdentity(operation)?.name ?? operation).font(.caption)
                        }
                    }
                }
                if let error = book.packageError {
                    Section {
                        Text(verbatim:error)
                        Button("Dismiss",action:book.clearPackageError)
                    } header: { Text("Package change failed") }
                }
                if tab == .discover { discovery } else { installed }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.top,8)
        .frame(maxWidth:760).frame(maxWidth:.infinity)
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("Packages").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for:DetailsRoute.self) { route in
            PackageDetails(book:book,item:route.item,originalSource:route.source,close:close)
        }
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done",action:close).accessibilityIdentifier("gallery-done") } }
        .pickerSearch(tab == .discover ? "Search Pi packages" : "Search installed packages",text:tab == .discover ? $query : $installedQuery)
        .task(id:searchTerm) {
            guard let term = searchTerm, completedQuery != term else { return }
            completedQuery = nil
            if !term.isEmpty {
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            }
            await search(term)
        }
    }

    private var tabPicker: some View {
        Picker("Package list",selection:$tab) {
            Text("Discover").tag(Tab.discover)
            Text("Installed").tag(Tab.installed)
        }
    }

    @ViewBuilder private var discovery: some View {
        let current = completedQuery == searchTerm
        ForEach(current ? catalog.packages : [],id:\.id) { item in
            NavigationLink(value:DetailsRoute(item:item,source:nil)) {
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:item.id).font(.headline)
                    if !item.summary.isEmpty { Text(verbatim:item.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 2) }
                    if book.installedPackages.contains(where:{ item.matches(source:$0) }) {
                        Label("Installed",systemImage:"checkmark.circle").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical,3)
            }
            .accessibilityIdentifier("gallery-package-" + item.id)
        }
        if !current || catalog.loading {
            ProgressView(catalog.packages.isEmpty ? "Finding packages…" : "Loading packages…")
                .frame(maxWidth:.infinity).padding(.vertical)
        } else if let error = catalog.error {
            Section {
                Text(verbatim:error).font(.subheadline)
                Button("Retry") {
                    Task {
                        if catalog.canLoadMore { await catalog.loadMore() }
                        else { await search(searchTerm ?? "") }
                    }
                }
            } header: { Text("Couldn’t load packages") }
        } else if catalog.canLoadMore {
            Button("Load more packages") { Task { await catalog.loadMore() } }
        } else if catalog.packages.isEmpty {
            if query.isEmpty { ContentUnavailableView("No packages found",systemImage:"shippingbox") }
            else { ContentUnavailableView.search(text:query) }
        }
    }

    @ViewBuilder private var installed: some View {
        let term = installedQuery.trimmingCharacters(in:.whitespacesAndNewlines)
        let sources = book.installedPackages.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) }
        ForEach(sources,id:\.self) { source in
            let item = catalog.packages.first { $0.matches(source:source) }
            let identity = GalleryPackage.npmIdentity(source)
            NavigationLink(value:DetailsRoute(item:item,source:source)) {
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:identity?.name ?? source).font(.headline)
                    if let spec = identity?.specification { Text(verbatim:spec).font(.caption).foregroundStyle(.secondary) }
                }.padding(.vertical,3)
            }
            .accessibilityIdentifier("installed-package-" + source)
        }
        if sources.isEmpty {
            if !term.isEmpty { ContentUnavailableView.search(text:term) }
            else if !book.canConfigure && !book.ready && book.packageOperation == nil && book.status != "Pi stopped" {
                ProgressView("Reading installed packages…").frame(maxWidth:.infinity).padding(.vertical)
            } else {
                ContentUnavailableView {
                    Label("No installed packages",systemImage:"shippingbox")
                } actions: {
                    Button("Discover packages") { tab = .discover }
                }
            }
        }
    }

    private func search(_ term:String) async {
        await catalog.search(term)
        if !Task.isCancelled, searchTerm == term { completedQuery = term }
    }
}

private struct PackageDetails: View {
    @ObservedObject var book:Notebook
    let item:GalleryPackage?
    let originalSource:String?
    let close:() -> Void
    @State private var confirmingRemoval = false
    private enum Change:Equatable { case install, remove }
    @State private var change:Change?
    @AccessibilityFocusState(for:.voiceOver) private var errorFocused:Bool
    @Environment(\.dismiss) private var dismiss

    private var installedSource:String? {
        if let originalSource { return book.installedPackages.contains(originalSource) ? originalSource : nil }
        guard let item else { return nil }
        return book.installedPackages.first { item.matches(source:$0) }
    }

    private var changingThisPackage:Bool {
        guard let operation = book.packageOperation else { return false }
        return operation == originalSource || item?.matches(source:operation) == true
    }

    var body: some View {
        List {
            Section {
                VStack(alignment:.leading,spacing:8) {
                    Image(systemName:"shippingbox").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                    Text(verbatim:item?.id ?? originalSource.flatMap(GalleryPackage.npmIdentity)?.name ?? originalSource ?? "")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if let item, !item.summary.isEmpty { Text(verbatim:item.summary).foregroundStyle(.secondary) }
                }.padding(.vertical,6)
                if let source = installedSource, let spec = GalleryPackage.npmIdentity(source)?.specification {
                    LabeledContent("Requested version",value:spec)
                }
                if let item { LabeledContent("Registry version", value:item.version) }
            }
            Section("Source") {
                Text(verbatim:installedSource ?? originalSource ?? item?.source ?? "")
                    .font(.callout.monospaced()).textSelection(.enabled)
                if let homepage = item?.homepage { Link("Homepage",destination:homepage) }
                if let repository = item?.repository { Link("Repository",destination:repository) }
            }
            Section {
                if changingThisPackage {
                    ProgressView(change == .remove ? "Removing package…" : change == .install ? "Installing package…" : "Changing package…")
                } else if let source = installedSource {
                    Button("Remove package",role:.destructive) { confirmingRemoval = true }
                        .disabled(!book.canChangeConfiguration)
                        .accessibilityIdentifier("gallery-remove")
                        .confirmationDialog("Remove this package?",isPresented:$confirmingRemoval,titleVisibility:.visible) {
                            Button("Remove",role:.destructive) {
                                change = .remove
                                book.clearPackageError()
                                book.removePackage(source)
                            }
                            Button("Cancel",role:.cancel) {}
                        } message: { Text(verbatim:source) }
                } else if let item {
                    Button("Install package",systemImage:"plus") {
                        change = .install
                        book.clearPackageError()
                        book.installPackage(item)
                    }.disabled(!book.canChangeConfiguration)
                     .accessibilityIdentifier("gallery-install")
                }
                if change != nil, let error = book.packageError {
                    Text(verbatim:error).foregroundStyle(.red).accessibilityFocused($errorFocused)
                }
            } footer: {
                if !book.canChangeConfiguration && book.packageOperation == nil {
                    Text("Package changes are available when Pi is ready and idle.")
                } else if let item, installedSource == nil {
                    Text("Install version " + item.version + " in Pi. Package extensions can use the tools and files available to your agent.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .frame(maxWidth:760).frame(maxWidth:.infinity)
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("Package details").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done",action:close).accessibilityIdentifier("gallery-done") } }
        .onChange(of:book.packageError) { _,error in if change != nil && error != nil { errorFocused = true } }
        .onChange(of:installedSource) { old,new in
            if change == .install && old == nil && new != nil {
                UIAccessibility.post(notification:.announcement,argument:"Package installed")
            } else if change == .remove && old != nil && new == nil {
                if originalSource != nil { dismiss() }
                UIAccessibility.post(notification:.announcement,argument:"Package removed")
            }
        }
    }
}
