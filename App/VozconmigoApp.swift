import AppIntents
import SwiftUI
import UniformTypeIdentifiers

@main struct VozconmigoApp: App {
    var body: some Scene {
        #if os(macOS)
            Window("Vozconmigo", id: "studio") {
                Root().frame(minWidth: 440, minHeight: 510)
            }.defaultSize(width: 770, height: 860)
        #else
            WindowGroup { Root() }
        #endif
    }
}

struct Root: View {
    @StateObject private var studio = Studio()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView(selection: $studio.page) {
            ForEach(Page.allCases, id: \.self) { page in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text(page.rawValue).font(.largeTitle.bold())
                            Spacer()
                            if studio.busy || studio.requesting { ProgressView().controlSize(.small) }
                            if page == .free || page == .song {
                                Text(page == .song && studio.speaker ? "스피커" : "정밀 측정")
                                    .font(.caption.bold()).padding(8).background(.thinMaterial, in: Capsule())
                            }
                        }
                        switch page {
                        case .free:
                            FreeView(studio: studio) {
                                studio.pickMIDI = false
                                studio.importing = true
                            }
                        case .song:
                            SongView(studio: studio) {
                                studio.pickMIDI = true
                                studio.importing = true
                            }
                        case .history: HistoryView(studio: studio)
                        case .settings: Options(studio: studio)
                        }
                    }.frame(maxWidth: 780).padding()
                }
                .background(Color.secondary.opacity(0.06))
                .tabItem { Label(page.rawValue, systemImage: page.icon) }.tag(page)
            }
        }
        .tint(.voice)
        .onChange(of: studio.page) { _, page in
            studio.stop()
            studio.stopPlayer()
            studio.clear()
            if page == .history { studio.reload() }
            if page == .settings { studio.inputs = Routing.inputs() }
        }
        .onChange(of: phase) { _, phase in
            if phase == .background {
                studio.stop()
                studio.stopPlayer()
            }
        }
        .onDisappear {
            studio.stop()
            studio.stopPlayer()
        }
        .task {
            studio.reload()
            while !Task.isCancelled {
                studio.tick()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        .fileImporter(
            isPresented: $studio.importing,
            allowedContentTypes: studio.pickMIDI ? [UTType(filenameExtension: "mid") ?? .data] : [.audio]
        ) { result in
            do { studio.importURL(try result.get(), midi: studio.pickMIDI) } catch {
                studio.message = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: $studio.exporting, document: studio.export, contentType: .wav,
            defaultFilename: studio.selected?.title ?? "Vozconmigo"
        ) { result in
            if case .failure(let error) = result { studio.message = error.localizedDescription }
            studio.export = nil
        }
        .alert(
            "Vozconmigo",
            isPresented: Binding(get: { studio.message != nil }, set: { if !$0 { studio.message = nil } })
        ) {
            Button("확인") { studio.message = nil }
        } message: {
            Text(studio.message ?? "")
        }
    }
}
