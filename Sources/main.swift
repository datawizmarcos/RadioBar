import SwiftUI
import AVFoundation
import AppKit

// MARK: - Model

struct Station: Codable, Identifiable, Hashable {
    let stationuuid: String
    let name: String
    let url_resolved: String
    let favicon: String?
    let tags: String?
    let state: String?
    let countrycode: String?
    let codec: String?
    let bitrate: Int?
    var id: String { stationuuid }

    var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var subtitle: String {
        var parts: [String] = []
        var place = flag(countrycode)
        if let s = state, !s.isEmpty { place += place.isEmpty ? s : " " + s }
        if !place.isEmpty { parts.append(place) }
        if let t = tags, !t.isEmpty {
            parts.append(t.split(separator: ",").prefix(2).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

func flag(_ code: String?) -> String {
    guard let code, code.count == 2 else { return "" }
    return code.uppercased().unicodeScalars
        .compactMap { UnicodeScalar(127397 + $0.value) }.map(String.init).joined()
}

struct Country: Codable, Hashable {
    let name: String          // nome em inglês, usado pela API
    let iso_3166_1: String
    let stationcount: Int
    var ptName: String { Locale(identifier: "pt_BR").localizedString(forRegionCode: iso_3166_1) ?? name }
}

struct Region: Codable, Hashable {
    let name: String
    let stationcount: Int
}

// MARK: - API (radio-browser.info, diretório aberto de rádios)

enum RadioAPI {
    static let base = "https://de1.api.radio-browser.info/json"

    static func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        var c = URLComponents(string: base)!
        c.path += path
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var req = URLRequest(url: c.url!)
        req.setValue("RadioBar/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func countries() async throws -> [Country] {
        let list: [Country] = try await get("/countries")
        return list.filter { $0.stationcount >= 3 && $0.iso_3166_1.count == 2 }
            .sorted { $0.ptName.localizedCompare($1.ptName) == .orderedAscending }
    }

    static func regions(of country: Country) async throws -> [Region] {
        let list: [Region] = try await get("/states/\(country.name)/")
        var seen = Set<String>()
        return list.filter { $0.stationcount >= 2 && !$0.name.isEmpty && seen.insert($0.name.lowercased()).inserted }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    static func fetch(_ path: String, _ query: [String: String]) async throws -> [Station] {
        var c = URLComponents(string: base + path)!
        c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var req = URLRequest(url: c.url!)
        req.setValue("RadioBar/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: req)
        let list = try JSONDecoder().decode([Station].self, from: data)
        var seen = Set<String>()
        return list.filter { !$0.url_resolved.isEmpty && seen.insert($0.cleanName.lowercased()).inserted }
    }

    static func top(country: String, state: String?, tag: String?) async throws -> [Station] {
        var q = ["order": "clickcount", "reverse": "true", "limit": "150", "hidebroken": "true"]
        if !country.isEmpty { q["countrycode"] = country }
        if let state, !state.isEmpty { q["state"] = state }
        if let tag, !tag.isEmpty { q["tag"] = tag }
        return try await fetch("/stations/search", q)
    }

    static func search(_ text: String, country: String) async throws -> [Station] {
        var q = ["name": text, "order": "clickcount", "reverse": "true",
                 "limit": "100", "hidebroken": "true"]
        if !country.isEmpty { q["countrycode"] = country }
        return try await fetch("/stations/search", q)
    }

    static func registerClick(_ s: Station) {
        guard let url = URL(string: "\(base)/url/\(s.stationuuid)") else { return }
        var req = URLRequest(url: url)
        req.setValue("RadioBar/1.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req).resume()
    }
}

// MARK: - Player

@MainActor
final class Player: NSObject, ObservableObject, AVPlayerItemMetadataOutputPushDelegate {
    @Published var current: Station?
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var nowPlaying = ""
    @Published var error: String?
    @Published var volume: Float = 0.8 { didSet { player.volume = volume; UserDefaults.standard.set(volume, forKey: "volume") } }
    @Published var favorites: [Station] = [] { didSet { saveFavorites() } }
    @Published var recents: [Station] = [] { didSet { saveRecents() } }

    private let player = AVPlayer()
    private var observers: [NSKeyValueObservation] = []
    private var itemObserver: NSKeyValueObservation?

    override init() {
        super.init()
        if UserDefaults.standard.object(forKey: "volume") != nil {
            volume = UserDefaults.standard.float(forKey: "volume")
        }
        player.volume = volume
        favorites = load("favorites")
        recents = load("recents")
        observers.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isBuffering = p.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.isPlaying = p.timeControlStatus != .paused
            }
        })
    }

    func play(_ s: Station) {
        guard let url = URL(string: s.url_resolved) else { return }
        error = nil
        nowPlaying = ""
        current = s
        let item = AVPlayerItem(url: url)
        let meta = AVPlayerItemMetadataOutput(identifiers: nil)
        meta.setDelegate(self, queue: .main)
        item.add(meta)
        itemObserver = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                if it.status == .failed {
                    self?.error = "Não foi possível tocar esta rádio."
                    self?.isPlaying = false
                }
            }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        RadioAPI.registerClick(s)
        recents.removeAll { $0.id == s.id }
        recents.insert(s, at: 0)
        if recents.count > 15 { recents.removeLast(recents.count - 15) }
    }

    func toggle() {
        if isPlaying { player.pause() }
        else if let c = current {
            // Rádio ao vivo: reconecta para não tocar áudio atrasado
            play(c)
        }
    }

    func stop() { player.pause(); player.replaceCurrentItem(with: nil); isPlaying = false }

    func isFavorite(_ s: Station) -> Bool { favorites.contains { $0.id == s.id } }
    func toggleFavorite(_ s: Station) {
        if isFavorite(s) { favorites.removeAll { $0.id == s.id } } else { favorites.append(s) }
    }

    nonisolated func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                                    didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                                    from track: AVPlayerItemTrack?) {
        let items = groups.flatMap { $0.items }
        Task { @MainActor in
            for item in items {
                if let v = try? await item.load(.stringValue) {
                    let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { self.nowPlaying = t; return }
                }
            }
        }
    }

    private func load(_ key: String) -> [Station] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Station].self, from: d)) ?? []
    }
    private func saveFavorites() { UserDefaults.standard.set(try? JSONEncoder().encode(favorites), forKey: "favorites") }
    private func saveRecents() { UserDefaults.standard.set(try? JSONEncoder().encode(recents), forKey: "recents") }
}

// MARK: - Views

let genres: [(String, String)] = [("", "Todos os gêneros"), ("sertanejo", "Sertanejo"), ("pop", "Pop"),
    ("rock", "Rock"), ("news", "Notícias"), ("sports", "Esportes"), ("gospel", "Gospel"),
    ("mpb", "MPB"), ("samba", "Samba / Pagode"), ("funk", "Funk"), ("jazz", "Jazz"),
    ("classical", "Clássica"), ("electronic", "Eletrônica"), ("80s", "Anos 80"), ("talk", "Talk"),
    ("hip hop", "Hip hop"), ("reggae", "Reggae"), ("latin", "Latina"), ("country", "Country"),
    ("oldies", "Antigas"), ("chillout", "Chillout / Lounge")]

enum Tab: String, CaseIterable { case explorar = "Explorar", favoritas = "Favoritas", recentes = "Recentes" }

struct ContentView: View {
    @EnvironmentObject var player: Player
    @State private var tab: Tab = .explorar
    @State private var stations: [Station] = []
    @State private var query = ""
    @AppStorage("country") private var country = "BR"   // "" = mundo todo
    @State private var state = ""
    @State private var genre = ""
    @State private var countries: [Country] = []
    @State private var regions: [Region] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 0) {
            NowPlayingBar()
            Divider()
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(10)

            if tab == .explorar { filters }

            list
            Divider()
            HStack {
                Text("Diretório: radio-browser.info").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Sair") { NSApp.terminate(nil) }.buttonStyle(.borderless).font(.caption)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .frame(width: 360, height: 560)
        .task { countries = (try? await RadioAPI.countries()) ?? [] }
        .task(id: "\(country)|\(countries.count)") {
            regions = []
            if let c = countries.first(where: { $0.iso_3166_1 == country }) {
                regions = (try? await RadioAPI.regions(of: c)) ?? []
            }
        }
        .onChange(of: country) { state = "" }
        .task(id: "\(query)|\(country)|\(state)|\(genre)|\(retry)") {
            // Espera o usuário parar de digitar antes de buscar
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    var filters: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Buscar rádio pelo nome…", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
            }
            .padding(7).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            Picker("", selection: $country) {
                Text("🌍 Mundo todo").tag("")
                if let br = countries.first(where: { $0.iso_3166_1 == "BR" }) {
                    Text("\(flag("BR")) \(br.ptName)").tag("BR")
                }
                Divider()
                ForEach(countries.filter { $0.iso_3166_1 != "BR" }, id: \.iso_3166_1) { c in
                    Text("\(flag(c.iso_3166_1)) \(c.ptName)").tag(c.iso_3166_1)
                }
                if !country.isEmpty && !countries.contains(where: { $0.iso_3166_1 == country }) {
                    Text("\(flag(country)) \(country)").tag(country)   // enquanto a lista carrega
                }
            }
            .labelsHidden()
            HStack {
                Picker("", selection: $state) {
                    Text(country.isEmpty ? "Todas as regiões" : "Todo o país").tag("")
                    ForEach(regions, id: \.name) { Text($0.name).tag($0.name) }
                }
                .labelsHidden()
                .disabled(country.isEmpty || regions.isEmpty)
                Picker("", selection: $genre) {
                    ForEach(genres, id: \.0) { Text($0.1).tag($0.0) }
                }.labelsHidden()
            }
            .disabled(!query.isEmpty)
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    @ViewBuilder var list: some View {
        let items: [Station] = switch tab {
            case .explorar: stations
            case .favoritas: player.favorites
            case .recentes: player.recents
        }
        if tab == .explorar && loading && stations.isEmpty {
            Spacer(); ProgressView(); Spacer()
        } else if tab == .explorar, let loadError {
            Spacer()
            VStack(spacing: 8) {
                Text(loadError).foregroundStyle(.secondary)
                Button("Tentar de novo") { retry += 1 }
            }
            Spacer()
        } else if items.isEmpty {
            Spacer()
            Text(tab == .favoritas ? "Toque na ★ de uma rádio para salvá-la aqui."
                 : tab == .recentes ? "As rádios que você ouvir aparecem aqui."
                 : "Nenhuma rádio encontrada.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            Spacer()
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { StationRow(station: $0) }
                }
            }
        }
    }

    func reload() async {
        loading = true; loadError = nil
        defer { loading = false }
        do {
            let q = query.trimmingCharacters(in: .whitespaces)
            let result = q.isEmpty
                ? try await RadioAPI.top(country: country, state: state, tag: genre)
                : try await RadioAPI.search(q, country: country)
            // Descarta resposta atrasada de uma busca que já foi substituída
            guard !Task.isCancelled else { return }
            stations = result
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            loadError = "Sem conexão com o diretório de rádios."
        }
    }
}

struct StationLogo: View {
    let station: Station?
    var size: CGFloat = 32
    var body: some View {
        Group {
            if let f = station?.favicon, let url = URL(string: f), !f.isEmpty {
                AsyncImage(url: url) { img in img.resizable().scaledToFit() }
                    placeholder: { placeholder }
            } else { placeholder }
        }
        .frame(width: size, height: size)
        .background(Color.white.opacity(0.9))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
    var placeholder: some View {
        ZStack {
            LinearGradient(colors: [.green, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "radio").foregroundStyle(.white).font(.system(size: size * 0.45))
        }
    }
}

struct StationRow: View {
    @EnvironmentObject var player: Player
    let station: Station
    @State private var hover = false

    var active: Bool { player.current?.id == station.id }

    var body: some View {
        HStack(spacing: 10) {
            StationLogo(station: station)
            VStack(alignment: .leading, spacing: 1) {
                Text(station.cleanName).lineLimit(1)
                    .fontWeight(active ? .semibold : .regular)
                    .foregroundStyle(active ? Color.accentColor : .primary)
                if !station.subtitle.isEmpty {
                    Text(station.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if active && player.isPlaying {
                Image(systemName: "waveform").foregroundStyle(Color.accentColor)
                    .symbolEffect(.variableColor.iterative, isActive: !player.isBuffering)
            }
            Button { player.toggleFavorite(station) } label: {
                Image(systemName: player.isFavorite(station) ? "star.fill" : "star")
                    .foregroundStyle(player.isFavorite(station) ? .yellow : .secondary)
            }
            .buttonStyle(.plain).help("Favoritar")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(hover ? Color.primary.opacity(0.07) : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { player.play(station) }
    }
}

struct NowPlayingBar: View {
    @EnvironmentObject var player: Player
    var body: some View {
        HStack(spacing: 12) {
            StationLogo(station: player.current, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(player.current?.cleanName ?? "Nenhuma rádio tocando")
                    .font(.headline).lineLimit(1)
                Group {
                    if let e = player.error { Text(e).foregroundStyle(.red) }
                    else if player.isBuffering { Text("Conectando…") }
                    else if !player.nowPlaying.isEmpty { Text(player.nowPlaying) }
                    else if player.current != nil { Text(player.isPlaying ? "Ao vivo" : "Pausado") }
                    else { Text("Escolha uma rádio abaixo") }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 6) {
                    Image(systemName: "speaker.fill").font(.caption2).foregroundStyle(.secondary)
                    Slider(value: $player.volume, in: 0...1).controlSize(.mini)
                    Image(systemName: "speaker.wave.3.fill").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
            }
            .buttonStyle(.plain)
            .disabled(player.current == nil)
            .keyboardShortcut("p", modifiers: .command)
            .help("Tocar / parar (⌘P)")
        }
        .padding(12)
    }
}

// MARK: - App

@main
struct RadioBarApp: App {
    @StateObject private var player = Player()
    var body: some Scene {
        Window("RadioBar", id: "main") {
            ContentView().environmentObject(player)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            ContentView().environmentObject(player)
        } label: {
            Image(systemName: player.isPlaying ? "radio.fill" : "radio")
        }
        .menuBarExtraStyle(.window)
    }
}
