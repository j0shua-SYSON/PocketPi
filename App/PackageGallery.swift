import SwiftUI
import SafariServices

struct PackageGallery: View {
    private enum Tab:Hashable { case discover, installed }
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
        .scrollDismissesKeyboard(.immediately)
        .overlay { emptyState }
        .overlay(alignment:.top) {
            // A new search keeps the old results readable but dimmed, with progress where it can be seen.
            if tab == .discover && !catalog.packages.isEmpty && completedQuery != searchTerm && catalog.error == nil {
                ProgressView().controlSize(.regular).padding(PocketSpacing.small).background(.regularMaterial,in:Circle()).padding(.top,PocketSpacing.small)
                    .accessibilityLabel("Searching packages")
            }
        }
        .frame(maxWidth:760).frame(maxWidth:.infinity)
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("Packages").navigationBarTitleDisplayMode(.inline)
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

    // View-based links: Settings drives its stack with a typed path, which silently drops value links of other types.
    private func details(item:GalleryPackage?,source:String?) -> some View {
        PackageDetails(book:book,catalog:catalog,fallback:item,originalSource:source,close:close)
    }
    @ViewBuilder private var discovery: some View {
        let stale = completedQuery != searchTerm
        ForEach(catalog.packages,id:\.id) { item in
            NavigationLink { details(item:item,source:nil) } label: {
                VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                    PocketRow(title:item.id,detail:item.summary)
                    if book.installedPackages.contains(where:{ item.matches(source:$0) }) {
                        Label { Text("Installed") } icon: { Image(systemName:"checkmark.circle.fill").foregroundStyle(.green) }
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical,3)
            }
            .opacity(stale ? 0.45 : 1)
            .accessibilityIdentifier("gallery-package-" + item.id)
        }
        if let error = catalog.error {
            Section {
                IssueLabel(error).font(.subheadline)
                Button("Try Again") {
                    Task {
                        if catalog.canLoadMore { await catalog.loadMore() }
                        else { await search(searchTerm ?? "") }
                    }
                }
            }
        } else if catalog.canLoadMore && !stale {
            ProgressView().frame(maxWidth:.infinity).listRowBackground(Color.clear)
                .accessibilityLabel("Loading more packages").task { await catalog.loadMore() }
        }
    }
    @ViewBuilder private var emptyState: some View {
        if book.packageOperation == nil && book.packageError == nil && book.packageReadError == nil {
            if tab == .discover && catalog.packages.isEmpty && catalog.error == nil {
                if catalog.loading || completedQuery != searchTerm { DelayedProgress("Finding packages…") }
                else if query.isEmpty { ContentUnavailableView("No Packages Found",systemImage:"shippingbox",description:Text("The package registry didn’t return any Pi packages.")) }
                else { ContentUnavailableView.search(text:query) }
            } else if tab == .installed && sources.isEmpty {
                if !book.installedPackagesLoaded { DelayedProgress("Loading packages…") }
                else if !installedQuery.isEmpty { ContentUnavailableView.search(text:installedQuery) }
                else { ContentUnavailableView { Label("No Installed Packages",systemImage:"shippingbox") } description: { Text("Packages add skills, commands and tools to Pi.") } actions: { Button("Discover Packages") { tab = .discover }.buttonStyle(.borderedProminent) } }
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
            NavigationLink { details(item:item,source:source) } label: {
                VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                    PocketRow(title:identity?.name ?? source,detail:identity?.specification.map { String(localized:"Version \($0)") } ?? "")
                    if item?.newer(than:source) == true {
                        Label("Update Available",systemImage:"arrow.down.circle.fill").font(.caption.weight(.medium)).foregroundStyle(.tint)
                    }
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
    @ObservedObject var catalog:PackageCatalog
    let fallback:GalleryPackage?
    let originalSource:String?
    /// Registry details can arrive after the page opens.
    private var item:GalleryPackage? {
        originalSource.flatMap { GalleryPackage.npmIdentity($0)?.name }.flatMap { catalog.metadata[$0] } ?? fallback
    }
    private var packageName:String? { originalSource.flatMap { GalleryPackage.npmIdentity($0)?.name } ?? item?.id }
    let close:(() -> Void)?
    @State private var confirmInstall = false
    @State private var website: PackageLink?
    @State private var confirmingRemoval = false
    private enum Change:Equatable { case install, remove }
    @State private var change:Change?
    @AccessibilityFocusState(for:.voiceOver) private var errorFocused:Bool
    @Environment(\.dismiss) private var dismiss

    /// Matched by package name, so the page still says Installed after an update changes the pinned version.
    private var installedSource:String? {
        if let originalSource, book.installedPackages.contains(originalSource) { return originalSource }
        if let name = packageName, let match = book.installedPackages.first(where:{ GalleryPackage.npmIdentity($0)?.name == name }) { return match }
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
                    Label { Text("Installed") } icon: { Image(systemName:"checkmark.circle.fill").foregroundStyle(.green) }
                    if let version = GalleryPackage.npmIdentity(source)?.specification { LabeledContent("Installed version",value:version) }
                }
                if let item {
                    LabeledContent("Latest version", value:item.version)
                    if let publisher = item.publisher { LabeledContent("Publisher",value:publisher) }
                    if let published = item.published {
                        let date = (try? Date(published,strategy:.iso8601)) ?? ISO8601DateFormatter().date(from:String(published.prefix(19)) + "Z")
                        LabeledContent("Published",value:date.map { $0.formatted(date:.abbreviated,time:.omitted) } ?? String(published.prefix(10)))
                    }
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
                    Button(installedSource == nil ? String(localized:"Install Package") : String(localized:"Update to \(item.version)")) { confirmInstall = true }
                        .disabled(!book.canChangeConfiguration).accessibilityIdentifier("gallery-install")
                        .confirmationDialog("Install " + item.id + "?",isPresented:$confirmInstall,titleVisibility:.visible) {
                            Button("Install version " + item.version) {
                                change = .install; book.clearPackageError(); book.installPackage(item)
                            }.accessibilityIdentifier("confirm-gallery-install")
                            Button("Cancel",role:.cancel) {}
                        } message: { Text("Its extensions can read and change the files available to Pi and use its tools. Pi restarts to apply the package.") }
                } footer: { Text(book.canChangeConfiguration ? "Pi restarts to apply the package. Chat is unavailable until it finishes." : "Available when Pi finishes its current work.") }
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
        .sensoryFeedback(.success,trigger:installedSource) { old,new in change != nil && old != new }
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
