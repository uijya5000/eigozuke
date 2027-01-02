import SwiftUI
import Combine
import WidgetKit

@main
@MainActor
struct EigozukeApp: App {
    @StateObject private var study = Study()
    @StateObject private var audio = AudioEngine()
    @StateObject private var immersion = Immersion()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(study)
                .environmentObject(audio)
                .environmentObject(immersion)
                .tint(.brand)
                .preferredColorScheme(.light)
        }
    }
}

enum Mode: String, CaseIterable {
    case lesson = "英語漬け"
    case listen = "聞き流し"
    case drill = "反射練習"
    case interval = "定期出題"
    case chat = "AI英会話"

    var icon: String {
        switch self {
        case .lesson: return "waveform.circle.fill"
        case .listen: return "headphones"
        case .drill: return "mic.fill"
        case .interval: return "clock.fill"
        case .chat: return "waveform"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @EnvironmentObject private var immersion: Immersion
    @ObservedObject private var route = LessonRoute.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("speed") private var speed = 1.0
    @AppStorage("loopMode") private var loopMode = 0
    @State private var mode: Mode = .lesson
    @State private var playOnArrival = false
    @State private var loaded = false
    @State private var countingFrom: Date?
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header.disabled(immersion.active)
            Divider()
            TabView(selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { tab in
                    ZStack {
                        Color.paper.ignoresSafeArea()
                        switch tab {
                        case .lesson: ImmersionView()
                        case .listen: ListeningView()
                        case .drill: ReflexView()
                        case .interval: IntervalView(active: mode == .interval)
                        case .chat: ConversationView()
                        }
                    }
                    .tabItem { Label(tab.rawValue, systemImage: tab.icon) }
                    .tag(tab)
                    .toolbar(immersion.active ? .hidden : .visible, for: .tabBar)
                    .toolbarBackground(.white, for: .tabBar)
                    .toolbarBackground(.visible, for: .tabBar)
                }
            }
        }
        .foregroundStyle(Color.ink)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            immersion.connect(study: study, player: audio)
            StudyReminders.refreshIfNeeded(data: study.data)
            widgetTime()
            if study.data.pending != nil { mode = .interval }
            study.refreshVoice(audio)
            audio.migrateSpeech(study.data.custom.flatMap(\.tracks))
            audio.rate = [0.75, 1, 1.25, 1.5].contains(speed) ? speed : 1
            audio.repeatMode = (0...2).contains(loopMode) ? loopMode : 0
            audio.load(study.deck.tracks, at: study.data.position)
            routeIfNeeded()
        }
        .onOpenURL { url in
            guard url.scheme == "eigozuke" else { return }
            if url.host == "lesson" { route.destination = .lesson }
            if url.host == "daily" { route.destination = .today }
        }
        .onChange(of: route.destination) { _, _ in routeIfNeeded() }
        .onChange(of: immersion.openLesson) { _, open in
            if open { mode = .lesson; immersion.openLesson = false }
        }
        .onChange(of: immersion.since) { _, _ in updateTime() }
        .onChange(of: audio.rate) { _, value in speed = value }
        .onChange(of: audio.repeatMode) { _, value in loopMode = value }
        .onChange(of: audio.index) { _, value in
            study.data.positions[study.deck.id] = value
        }
        .onChange(of: mode) { _, tab in
            if immersion.active && tab != .lesson { mode = .lesson; return }
            audio.cancelRecording()
            audio.pause()
            if tab == .listen && playOnArrival { playOnArrival = false; audio.play() }
        }
        .onChange(of: study.sheet) { _, sheet in
            if sheet != nil { audio.cancelRecording() }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .background { audio.cancelRecording() }
            if newPhase == .active { StudyReminders.refreshIfNeeded(data: study.data); routeIfNeeded() }
            updateTime()
            if newPhase == .background { study.flushTime() }
        }
        .onChange(of: audio.playing) { _, _ in updateTime() }
        .onReceive(tick) { _ in
            if countingFrom != nil || audio.playing || immersion.since != nil { updateTime() }
        }
        .sheet(item: $study.sheet) { sheet in
            switch sheet {
            case .stats: StatsView()
            case .settings: SettingsView()
            case .decks: DeckLibrary()
            case .create: CreateDeck()
            }
        }
        .alert("えいご漬け", isPresented: Binding(
            get: { audio.errorMessage != nil || study.notice != nil },
            set: { if !$0 { audio.errorMessage = nil; study.notice = nil } }
        )) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text(audio.errorMessage ?? study.notice ?? "")
        }
    }

    private func routeIfNeeded() {
        guard loaded, let next = route.destination else { return }
        route.destination = nil
        guard !immersion.active, !audio.recording, study.sheet == nil else { return }
        switch next {
        case .lesson: mode = .lesson
        case .today, .listen:
            study.select(Deck.basic.id, audio: audio)
            if next == .today {
                audio.select(StudyWidgetData.phrase(on: Date()), autoplay: false)
            } else if mode == .listen {
                audio.play()
            } else { playOnArrival = true }
            mode = .listen
        }
    }

    private func widgetTime() {
        guard let shared = StudyWidgetData.defaults else { return }
        let minutes = study.data.stats.seconds / 60
        let date = shared.object(forKey: "date") as? Date ?? .distantPast
        guard shared.integer(forKey: "minutes") != minutes || !Calendar.current.isDateInToday(date) else { return }
        shared.set(minutes, forKey: "minutes")
        shared.set(Date(), forKey: "date")
        WidgetCenter.shared.reloadTimelines(ofKind: "DailyEnglish")
    }

    private func updateTime() {
        let now = Date()
        if !Calendar.current.isDate(study.data.stats.date, inSameDayAs: now) {
            study.data.startDayIfNeeded(now)
            countingFrom = nil
        }
        if let start = countingFrom {
            let elapsed = max(0, Int(now.timeIntervalSince(start)))
            if elapsed > 0 {
                study.recordTime(elapsed)
                countingFrom = start.addingTimeInterval(Double(elapsed))
            }
        }
        countingFrom = (audio.playing || immersion.since != nil) ? (countingFrom ?? now) : nil
        if countingFrom == nil { study.flushTime() }
        widgetTime()
    }

    private var header: some View {
        HStack(spacing: 10) {
            BrandMark()
            Text("えいご漬け").font(.system(.title3, design: .rounded, weight: .heavy))
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Button {
                study.data.startDayIfNeeded()
                study.sheet = .stats
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                    Text("今日")
                    Text(String.clock(Double(study.data.stats.seconds))).monospacedDigit().bold()
                }
                .font(.caption.weight(.medium)).foregroundStyle(Color.brand)
                .padding(.horizontal, 11).padding(.vertical, 8)
                .background(Color.mist, in: Capsule())
                .frame(minHeight: 44)
            }
            Button { study.sheet = .settings } label: {
                Image(systemName: "gearshape").font(.title3.weight(.medium))
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("設定")
        }
        .buttonStyle(.plain)
        .padding(.leading, 19).padding(.trailing, 8).padding(.vertical, 6)
        .background(.white)
    }
}

private struct BrandMark: View {
    var body: some View {
        HStack(spacing: 2.5) {
            Capsule().frame(height: 9)
            Capsule().frame(height: 20)
            VStack(spacing: 2) {
                Circle().fill(.orange).frame(height: 5)
                Capsule().frame(height: 14)
            }.offset(y: 3)
            Capsule().frame(height: 25)
            Capsule().frame(height: 11)
        }
        .frame(width: 31, height: 30).foregroundStyle(Color.brand)
        .accessibilityHidden(true)
    }
}

extension Color {
    static let brand = Color(red: 0.33, green: 0.31, blue: 0.86)
    static let mist = Color(red: 0.94, green: 0.935, blue: 1)
    static let paper = Color(red: 0.961, green: 0.965, blue: 0.985)
    static let ink = Color(red: 0.12, green: 0.13, blue: 0.23)
    static let detail = Color(red: 0.36, green: 0.38, blue: 0.47)
    static let rose = Color(red: 0.92, green: 0.28, blue: 0.41)
}

extension View {
    func panel() -> some View {
        background(.white)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: Color.ink.opacity(0.055), radius: 10, y: 4)
    }

    func supportText() -> some View {
        font(.footnote).foregroundStyle(Color.detail)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ActionStyle: ButtonStyle {
    var primary = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(primary ? Color.white : Color.brand)
            .background(primary ? Color.brand : Color.mist,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct SceneHeader: View {
    let image: String
    let title: String
    var body: some View {
        Image(image).resizable().scaledToFit()
            .overlay(alignment: .topLeading) {
                Text(title).font(.subheadline.bold())
                    .padding(.horizontal, 13).padding(.vertical, 7)
                    .background(.white.opacity(0.94), in: Capsule()).padding(13)
            }
    }
}

struct LevelPicker: View {
    @Binding var level: Level

    var body: some View {
        Picker("難易度", selection: $level) {
            ForEach(Level.allCases) { item in Text(item.label).tag(item) }
        }.pickerStyle(.segmented)
    }
}
