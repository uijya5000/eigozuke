import SwiftUI

struct ListeningView: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @AppStorage("shuffle") private var shuffle = false
    @AppStorage("showEnglish") private var showEnglish = true
    @State private var revealed = false
    @State private var seekTime: Double?
    @State private var showPoint = false
    @State private var favoritesOnly = false

    private var phrase: Phrase { study.deck.phrases[current] }
    private var current: Int { min(audio.index, study.deck.phrases.count - 1) }
    private var rows: [Int] {
        study.deck.phrases.indices.filter { !favoritesOnly || study.data.isFavorite($0) }
    }
    private var repeating: String {
        ["リピートなし", "全フレーズをリピート", "このフレーズをリピート"][audio.repeatMode]
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 17) {
                    DeckBar().id("top")
                    VStack(spacing: 0) {
                        PhraseCover(index: current)
                        VStack(spacing: 16) {
                            prompt
                            VStack(spacing: 9) {
                                timeline
                                controls
                            }
                            stages
                            if !study.deck.bundled {
                                Text(audio.loading ? "音声を準備中…" : audio.hasOffline(study.deck.tracks) ? "オフライン再生できます" : "初回は全フレーズの日英音声をOpenAIで生成し、端末に保存します。")
                                    .supportText()
                            }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 20)
                    }.panel()
                    DisclosureGroup(isExpanded: $showPoint) {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(phrase.point).font(.subheadline)
                            PhraseDetails(phrase: phrase, deck: study.deck)
                            if let another = phrase.alternatives.first {
                                Text(another).font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.brand)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 9)
                    } label: {
                        Label("学びのポイント", systemImage: "lightbulb")
                            .font(.subheadline.bold())
                    }
                    .padding(17).panel()
                    queue(proxy)
                }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 28)
                    .frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
        }
        .onAppear { audio.shuffle = shuffle }
        .onChange(of: shuffle) { _, value in audio.shuffle = value }
        .onChange(of: current) { _, _ in revealed = false; seekTime = nil }
        .onChange(of: study.deck.id) { _, _ in
            revealed = false
            favoritesOnly = false
            seekTime = nil
        }
    }

    private var prompt: some View {
        VStack(spacing: 7) {
            Text(phrase.japanese)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            if showEnglish || revealed {
                Text(phrase.english)
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .foregroundStyle(Color.brand)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button("英語を表示") { revealed = true }
                    .font(.subheadline.bold())
            }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 66)
    }

    private var timeline: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(
                get: { min(max(seekTime ?? audio.elapsed, 0), max(0, audio.duration)) },
                set: { seekTime = $0 }
            ), in: 0...max(audio.duration, 0.01), onEditingChanged: { editing in
                if !editing, let target = seekTime {
                    audio.seek(to: target)
                    seekTime = nil
                }
            }).disabled(audio.duration <= 0 || audio.loading)
                .accessibilityLabel("再生位置")
            HStack {
                Text(String.clock(seekTime ?? audio.elapsed))
                Spacer()
                Text(String.clock(audio.duration))
            }.font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(Color.detail)
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                audio.repeatMode = (audio.repeatMode + 1) % 3
            } label: {
                Image(systemName: audio.repeatMode == 2 ? "repeat.1" : "repeat")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(audio.repeatMode == 0 ? Color.detail : Color.brand)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel(repeating)
            Spacer(minLength: 0)
            Button { audio.previous() } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title2).frame(width: 44, height: 44)
            }.accessibilityLabel("前のフレーズ")
            Spacer(minLength: 0)
            Button {
                if audio.loading { audio.stop() } else { audio.toggle() }
            } label: {
                ZStack {
                    Circle().fill(Color.brand)
                        .shadow(color: Color.brand.opacity(0.26), radius: 7, y: 4)
                    if audio.loading {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: audio.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 29, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: audio.playing ? 0 : 2)
                    }
                }.frame(width: 72, height: 72)
            }.accessibilityLabel(audio.loading ? "準備を中止" : audio.playing ? "一時停止" : "再生")
            Spacer(minLength: 0)
            Button { audio.next() } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title2).frame(width: 44, height: 44)
            }.accessibilityLabel("次のフレーズ")
            Spacer(minLength: 0)
            Menu {
                ForEach([0.75, 1, 1.25, 1.5], id: \.self) { rate in
                    Button {
                        audio.rate = rate
                    } label: {
                        if audio.rate == rate {
                            Label(speed(rate), systemImage: "checkmark")
                        } else {
                            Text(speed(rate))
                        }
                    }
                }
            } label: {
                Text(speed(audio.rate)).font(.system(.subheadline, design: .rounded, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 48, height: 44)
            }.accessibilityLabel("再生速度 \(speed(audio.rate))")
        }.buttonStyle(.plain)
    }

    private func speed(_ rate: Double) -> String { rate == 1 ? "1.0×" : "\(rate)×" }

    private var stages: some View {
        HStack(spacing: 3) {
            ForEach(0..<4, id: \.self) { step in
                if step > 0 {
                    Image(systemName: "chevron.right").font(.caption2)
                        .foregroundStyle(Color.detail.opacity(0.5))
                }
                Text(["日本語", "3秒考える", "英語", "英語"][step])
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(step == audio.stage ? Color.brand : Color.detail)
                    .padding(.vertical, 7).padding(.horizontal, 7)
                    .background(step == audio.stage ? Color.mist : Color.clear, in: Capsule())
            }
        }.lineLimit(1).minimumScaleFactor(0.75)
    }

    private func queue(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("フレーズ一覧").font(.headline)
                Button { shuffle.toggle() } label: {
                    Image(systemName: "shuffle").frame(width: 44, height: 44)
                        .foregroundStyle(shuffle ? Color.white : Color.detail)
                        .background(shuffle ? Color.brand : Color.clear, in: Circle())
                }.accessibilityLabel("シャッフル").accessibilityValue(shuffle ? "オン" : "オフ")
                Spacer()
                Button {
                    favoritesOnly.toggle()
                } label: {
                    Label("お気に入り", systemImage: favoritesOnly ? "heart.fill" : "heart")
                        .font(.caption.bold()).foregroundStyle(favoritesOnly ? Color.rose : Color.detail)
                        .frame(minHeight: 44)
                }
            }.padding(.horizontal, 16).padding(.vertical, 4)
            if rows.isEmpty {
                Text("ハートを押してフレーズを追加できます。").supportText().padding()
            }
            ForEach(rows, id: \.self) { i in
                Divider()
                HStack(spacing: 5) {
                    Button {
                        audio.select(i, autoplay: true)
                        withAnimation { proxy.scrollTo("top", anchor: .top) }
                    } label: {
                        HStack(spacing: 10) {
                            Group {
                                if current == i && audio.playing {
                                    Image(systemName: "waveform")
                                } else {
                                    Text(String.number(i + 1)).monospacedDigit()
                                }
                            }.font(.footnote.bold()).foregroundStyle(current == i ? Color.brand : Color.detail)
                                .frame(width: 25)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(study.deck.phrases[i].japanese).font(.subheadline.weight(.semibold))
                                if showEnglish {
                                    Text(study.deck.phrases[i].english).supportText()
                                }
                            }.multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }.padding(.vertical, 14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Heart(index: i)
                }.padding(.leading, 12).padding(.trailing, 5)
                    .background(current == i ? Color.mist.opacity(0.68) : Color.white)
            }
        }.panel()
    }
}

struct DeckBar: View {
    @EnvironmentObject private var study: Study
    var body: some View {
        HStack {
            Button { study.sheet = .decks } label: {
                HStack(spacing: 7) {
                    Image(systemName: "books.vertical.fill").foregroundStyle(Color.brand)
                    Text(study.deck.title).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption)
                }.font(.headline).frame(minHeight: 44)
            }.buttonStyle(.plain)
            Spacer(minLength: 6)
            Button { study.sheet = .create } label: {
                Label("お題を作る", systemImage: "sparkles")
                    .font(.subheadline.bold()).foregroundStyle(Color.brand)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Color.mist, in: Capsule()).frame(minHeight: 44)
            }.layoutPriority(1)
        }
    }
}

struct PhraseCover: View {
    @EnvironmentObject private var study: Study
    let index: Int

    var body: some View {
        Image("sea").resizable().scaledToFit()
            .overlay(alignment: .top) {
                HStack {
                    Text("\(String.number(index + 1)) / \(String.number(study.deck.phrases.count))")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .monospacedDigit().padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.white.opacity(0.95), in: Capsule())
                    Spacer()
                    Heart(index: index).background(.white.opacity(0.96), in: Circle())
                }.padding(.horizontal, 13).padding(.top, 9)
            }
    }
}

private struct Heart: View {
    @EnvironmentObject private var study: Study
    let index: Int
    private var selected: Bool { study.data.isFavorite(index) }

    var body: some View {
        Button {
            study.data.toggleFavorite(index)
        } label: {
            Image(systemName: selected ? "heart.fill" : "heart")
                .font(.title3.weight(.medium))
                .foregroundStyle(selected ? Color.rose : Color.detail)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(selected ? "お気に入りから外す" : "お気に入りに追加")
        .sensoryFeedback(.selection, trigger: selected)
    }
}
