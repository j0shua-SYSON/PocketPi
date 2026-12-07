import SwiftUI
import SafariServices

struct PackageGallery: View {
    private enum Tab:Hashable { case discover, installed }
    private struct DetailsRoute:Hashable {
        let item:GalleryPackage?
        let source:String?
    }
    @Bindable var book:Notebook
    var close:(() -> Void)? = nil
    @StateObject private var catalog = PackageCatalog()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var tab = Tab.discover
    @State private var query = ""
    @State private var installedQuery = ""
    @State private var completedQuery:String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var searchTerm:String? {
        tab == .discover ? query.trimmingCharacters(in:.whitespacesAndNewlines) : nil
    }

    var body: some View {
        List {
                if book.packageOperation != nil { PackageProgress(book:book) }
                if let error = book.packageError { PackageProblem(book:book,error:error) }
                if let error = book.packageReadError {
                    Section("Couldn’t read installed packages") { IssueLabel(error); Button("Try Again",action:book.refreshPackages) }
                }
                if tab == .discover { discovery } else { installed }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .overlay { emptyState }
        .animation(reduceMotion ? nil : .default,value:catalog.packages.map(\.id))
        .frame(maxWidth:760).frame(maxWidth:.infinity)
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("Packages").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for:DetailsRoute.self) { route in
            PackageDetails(book:book,item:route.source.flatMap { GalleryPackage.npmIdentity($0)?.name }.flatMap { catalog.metadata[$0] } ?? route.item,originalSource:route.source,close:close)
        }
         .toolbar {
            ToolbarItem(placement:.principal) {
                if typeSize.isAccessibilitySize { tabPicker.pickerStyle(.menu) } else { tabPicker.pickerStyle(.segmented) }
            }
            if let close { ToolbarItem(placement:.confirmationAction) { SheetClose(action:close).accessibilityIdentifier("gallery-done") } }
        }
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
        ForEach(catalog.packages,id:\.id) { item in
            NavigationLink(value:DetailsRoute(item:item,source:nil)) {
                VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                    PocketRow(title:item.id,detail:item.summary)
                    if book.installedPackages.contains(where:{ item.matches(source:$0) }) {
                        Label("Installed",systemImage:"checkmark.circle").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical,3)
            }
            .accessibilityIdentifier("gallery-package-" + item.id)
        }
        if (!current || catalog.loading) && !catalog.packages.isEmpty {
            DelayedProgress("Loading packages…",inline:true)
                .frame(maxWidth:.infinity).padding(.vertical)
        } else if let error = catalog.error {
            Section {
                IssueLabel(error).font(.subheadline)
                Button("Try Again") {
                    Task {
                        if catalog.canLoadMore { await catalog.loadMore() }
                        else { await search(searchTerm ?? "") }
                    }
                }
            }
        } else if catalog.canLoadMore {
            ProgressView().accessibilityLabel("Loading more packages").task { await catalog.loadMore() }
        }
    }
    @ViewBuilder private var emptyState: some View {
        if book.packageOperation == nil && book.packageError == nil && book.packageReadError == nil {
            if tab == .discover && catalog.packages.isEmpty && catalog.error == nil {
                if catalog.loading || completedQuery != searchTerm { DelayedProgress("Finding packages…") }
                else if query.isEmpty { ContentUnavailableView("No packages found",systemImage:"shippingbox") }
                else { ContentUnavailableView.search(text:query) }
            } else if tab == .installed && sources.isEmpty {
                if !book.installedPackagesLoaded { DelayedProgress("Loading packages…") }
                else if !installedQuery.isEmpty { ContentUnavailableView.search(text:installedQuery) }
                else { ContentUnavailableView { Label("No installed packages",systemImage:"shippingbox") } actions: { Button("Discover Packages") { tab = .discover } } }
            }
        }
    }
    private var sources: [String] {
        book.installedPackages.filter { installedQuery.isEmpty || $0.localizedStandardContains(installedQuery) }
    }

    @ViewBuilder private var installed: some View {
        ForEach(sources,id:\.self) { source in
            let item = GalleryPackage.npmIdentity(source).flatMap { catalog.metadata[$0.name] }
            let identity = GalleryPackage.npmIdentity(source)
            NavigationLink(value:DetailsRoute(item:item,source:source)) {
                VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                    Text(verbatim:identity?.name ?? source).font(.headline)
                    if let spec = identity?.specification { Text(verbatim:spec).font(.caption).foregroundStyle(.secondary) }
                    if item?.newer(than:source) == true { Label("Update available",systemImage:"arrow.down.circle").font(.caption) }
                }.padding(.vertical,3)
            }
            .accessibilityIdentifier("installed-package-" + source)
            .task(id:source) { await catalog.readMetadata(source) }
        }
    }

    private func search(_ term:String) async {
        await catalog.search(term)
        if !Task.isCancelled, searchTerm == term { completedQuery = term }
    }
}

private struct PackageDetails: View {
    @Bindable var book:Notebook
    let item:GalleryPackage?
    let originalSource:String?
    let close:(() -> Void)?
    @State private var confirmInstall = false
    @State private var website: PackageLink?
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
                VStack(alignment:.leading,spacing:PocketSpacing.small) {
                    Image(systemName:"shippingbox").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                    Text(verbatim:item?.id ?? originalSource.flatMap(GalleryPackage.npmIdentity)?.name ?? originalSource ?? "")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if let item, !item.summary.isEmpty { Text(verbatim:item.summary).foregroundStyle(.secondary) }
                }.padding(.vertical,6)
                if let source = installedSource {
                    Label("Installed",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                    if let version = GalleryPackage.npmIdentity(source)?.specification { LabeledContent("Installed version",value:version) }
                }
                if let item {
                    LabeledContent("Latest version", value:item.version)
                    if let publisher = item.publisher { LabeledContent("Publisher",value:publisher) }
                    if let published = item.published { LabeledContent("Published", value:String(published.prefix(10))) }
                    if let downloads = item.downloads { LabeledContent("Weekly downloads",value:downloads.formatted()) }
                }
            }
            Section("Source") {
                Text(verbatim:installedSource ?? originalSource ?? item?.source ?? "")
                    .font(.callout.monospaced()).textSelection(.enabled)
                if let homepage = item?.homepage { Button { website = PackageLink(url:homepage) } label: { LabeledContent("Homepage",value:homepage.host ?? homepage.absoluteString) } }
                if let repository = item?.repository { Button { website = PackageLink(url:repository) } label: { LabeledContent("Repository",value:repository.host ?? repository.absoluteString) } }
            }
            if changingThisPackage { Section { PackageProgress(book:book) } }
            if let item, installedSource == nil || installedSource.map(item.newer(than:)) == true {
                Section {
                    Button(installedSource == nil ? "Install package" : "Update to " + item.version) { confirmInstall = true }
                        .disabled(!book.canChangeConfiguration).accessibilityIdentifier("gallery-install")
                        .confirmationDialog("Install " + item.id + "?",isPresented:$confirmInstall,titleVisibility:.visible) {
                            Button("Install version " + item.version) {
                                change = .install; book.clearPackageError(); book.installPackage(item)
                            }.accessibilityIdentifier("confirm-gallery-install")
                            Button("Cancel",role:.cancel) {}
                        } message: { Text("Its extensions can read and change the files available to Pi and use its tools. Pi restarts to apply the package.") }
                } footer: { Text("Chat is unavailable while Pi applies package changes.") }
            }
            if let error = book.packageError { Section { PackageProblem(book:book,error:error) } }
            if let source = installedSource, !changingThisPackage {
                Section {
                    Button("Remove Package",role:.destructive) { confirmingRemoval = true }
                        .disabled(!book.canChangeConfiguration).accessibilityIdentifier("gallery-remove")
                        .confirmationDialog("Remove " + (GalleryPackage.npmIdentity(source)?.name ?? source) + "?",isPresented:$confirmingRemoval,titleVisibility:.visible) {
                            Button("Remove",role:.destructive) { change = .remove; book.clearPackageError(); book.removePackage(source) }
                            Button("Cancel",role:.cancel) {}
                        } message: { Text("Pi restarts. This package’s commands and tools are removed.") }
                } footer: { if !book.canConfigure { Text("Pi is restarting to load the package.") } }
            }
        }
        .sheet(item:$website) { SafariPage(url:$0.url).ignoresSafeArea() }
        .sensoryFeedback(.success,trigger:installedSource)
        .sensoryFeedback(.error,trigger:book.packageError) { _,new in new != nil }
        .listStyle(.insetGrouped)
        .frame(maxWidth:760).frame(maxWidth:.infinity)
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("Package Details").navigationBarTitleDisplayMode(.inline)
        .toolbar { if let close { ToolbarItem(placement:.confirmationAction) { SheetClose(action:close).accessibilityIdentifier("gallery-done") } } }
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


private struct PackageLink: Identifiable { let url: URL; var id: URL { url } }
private struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url:url) }
    func updateUIViewController(_ view: SFSafariViewController, context: Context) {}
}
struct PackageProgress: View {
    let book:Notebook
    var body: some View {
        NoticeLayout {
            ProgressView()
            VStack(alignment:.leading) {
                Text(book.packageCaption ?? "Applying package…")
                if !book.packageProgress.isEmpty { Text(verbatim:book.packageProgress).font(.caption).adaptiveLines(1) }
            }
            Spacer()
            Button("Cancel",action:book.rpc.cancelPackage).buttonStyle(.borderless)
        }
    }
}
struct PackageProblem: View {
    let book: Notebook
    let error: String
    var body: some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            IssueLabel(error)
            if !book.packageDetails.isEmpty { ErrorDetails(detail:book.packageDetails) }
            HStack { Button("Try Again",action:book.retryPackage).disabled(!book.canChangeConfiguration); Button("Dismiss",action:book.clearPackageError) }
        }.buttonStyle(.borderless)
    }
}
