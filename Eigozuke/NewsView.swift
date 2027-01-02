import Foundation
import SwiftUI

struct NewsArticle: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let source: String
    let publishedAt: String
    let fetchedAt: String
    let url: String
    let topic: String

    var link: URL? {
        guard let parts = URLComponents(string: url), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), host.contains("."), !host.hasSuffix(".local"),
              host.last?.isLetter == true, parts.user == nil, parts.password == nil,
              parts.port == nil else { return nil }
        return parts.url
    }

    static func dateLabel(_ value: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: value) ?? ISO8601DateFormatter().date(from: value) else {
            return "日時不明"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
        formatter.dateFormat = "yyyy/M/d HH:mm"
        return formatter.string(from: date)
    }
}

struct NewsBulletin: Decodable {
    let registered: [String]
    let articles: [NewsArticle]
    let missing: [String]
    let checkedAt: String?
}

enum NewsAction: Encodable {
    case read
    case refresh([String])
    case save([String])
    case clear

    private enum CodingKeys: CodingKey { case action, topics, publicSearch }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .read: try values.encode("read", forKey: .action)
        case .clear: try values.encode("clear", forKey: .action)
        case .refresh(let topics), .save(let topics):
            if case .save = self {
                try values.encode("save", forKey: .action)
            } else {
                try values.encode("refresh", forKey: .action)
            }
            try values.encode(topics, forKey: .topics)
            try values.encode(true, forKey: .publicSearch)
        }
    }
}

struct AIUsageSection: View {
    let client: AIClient
    @EnvironmentObject private var study: Study
    @AppStorage(AIClient.limitKey) private var dailyLimit = 100
    @State private var usage: AIUsage?
    @State private var approved = false
    @State private var error = ""
    @State private var checking = false

    var body: some View {
        Section("AIの送信許可と利用上限") {
            if let usage {
                LabeledContent("作問と採点", value: usage.providerName)
                LabeledContent("会話・録音と読み上げ", value: "OpenAI")
                if !usage.textReady { Text("サーバーで作問・採点の設定が必要です。").supportText() }
                if !usage.openAIReady { Text("サーバーでOpenAIの設定が必要です。").supportText() }
                Toggle("上記のAIへの送信を許可", isOn: Binding(
                    get: { approved },
                    set: { value in
                        client.approve(value ? usage : nil)
                        approved = client.approved(usage)
                        study.client = client
                    }
                )).disabled(checking)
                Text("テーマ・メモ・回答は作問と採点に、録音・会話・読み上げる文は音声と英会話に使います。許可を外すと新しいAI送信を停止します。")
                    .supportText()
                Stepper("1日あたり \(dailyLimit) 回まで", value: $dailyLimit, in: 0...1000, step: 5)
                LabeledContent("今日の利用", value: "\(usage.used) / \(min(usage.limit, dailyLimit)) 回")
                if let estimate = usage.estimate {
                    LabeledContent("今日の概算", value: String(format: "%.2f 円", estimate))
                    if let ceiling = usage.dailyYen {
                        LabeledContent("概算による停止額", value: String(format: "%.2f 円", ceiling))
                    }
                    Text("管理者の設定単価による目安です。請求額とは異なる場合があります。").supportText()
                } else {
                    Text("概算単価は未設定です。音声での1往復は通常、文字起こし・会話・読み上げの3回です。").supportText()
                }
                Text("このサーバー全体の利用回数で判定します。日本時間0時にリセットされます。").supportText()
            } else if client.consentGranted {
                Button("送信の許可を取り消す", role: .destructive) {
                    client.approve(nil)
                    study.client = client
                }
            }
            if !error.isEmpty { Text(error).supportText() }
            if checking {
                ProgressView("送信先を確認中…")
            } else {
                Button("送信先と利用状況を確認") { Task { await refresh() } }
            }
        }
        .task(id: client.configurationID) { await refresh() }
    }

    private func refresh() async {
        checking = true
        usage = nil
        error = ""
        defer { checking = false }
        do {
            let report = try await client.usage()
            guard study.client?.configurationID == client.configurationID else { return }
            if client.consentGranted && !client.approved(report) {
                client.approve(nil)
                study.client = client
                error = "送信先が変更されました。改めてご確認ください。"
            }
            approved = client.approved(report)
            usage = report
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct NewsView: View {
    let choose: ((NewsArticle) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @State private var keywords = ""
    @State private var publicSearch = false
    @State private var feed: NewsBulletin?
    @State private var level = Level.standard
    @State private var count = 3
    @State private var progress: Task<Void, Never>?
    @State private var message = ""
    @State private var confirmClear = false

    init(choose: ((NewsArticle) -> Void)? = nil) { self.choose = choose }

    var body: some View {
        NavigationStack {
            List {
                if study.client == nil {
                    Text("設定でAIサーバーに接続してください。").supportText()
                } else {
                    controls
                    if progress != nil { ProgressView("処理中…") }
                    if let feed {
                        results(feed)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("最新ニュース")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(progress == nil ? "閉じる" : "キャンセル") {
                        progress?.cancel()
                        dismiss()
                    }
                }
            }
            .alert("ニュース", isPresented: Binding(
                get: { !message.isEmpty }, set: { if !$0 { message = "" } }
            )) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(message) }
            .confirmationDialog("サーバーの毎朝の登録を解除し、取得した見出しを削除しますか？",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button("登録解除", role: .destructive) { search(.clear) }
            }
        }
        .onAppear { if feed == nil { search(.read) } }
        .onDisappear { progress?.cancel() }
    }

    private var topics: [String] {
        keywords.components(separatedBy: CharacterSet(charactersIn: "、,，"))
            .map { $0.trimmed }.filter { !$0.isEmpty }
    }

    private var controls: some View {
        Section {
            TextField("例　金融、SMBC", text: $keywords)
                .onChange(of: keywords) { _, _ in publicSearch = false }
                .autocorrectionDisabled()
            Toggle("公開できる検索語です", isOn: $publicSearch)
            Button("今すぐ検索") { search(.refresh(topics)) }
                .disabled(!publicSearch || !(1...3).contains(topics.count))
            Button("毎朝のテーマに登録して検索") { search(.save(topics)) }
                .disabled(!publicSearch || !(1...3).contains(topics.count))
            if let feed, !feed.registered.isEmpty {
                LabeledContent("毎朝6時", value: feed.registered.joined(separator: "、"))
                Button("毎朝の登録を解除", role: .destructive) { confirmClear = true }
            }
        } header: {
            Text("公開テーマを3件まで")
        } footer: {
            Text("検索語をGoogle ニュースとBingに送ります。1件40文字以内で「、」で区切ります。機密は含めないでください。毎朝の登録はサーバー利用者共通で、日本時間6時に更新します。")
        }
        .disabled(progress != nil)
    }

    @ViewBuilder
    private func results(_ bulletin: NewsBulletin) -> some View {
        if let checked = bulletin.checkedAt {
            Text("最終確認　\(NewsArticle.dateLabel(checked))（日本時間）").supportText()
        }
        if !bulletin.missing.isEmpty {
            Text("直近7日間の見出しを取得できませんでした（\(bulletin.missing.joined(separator: "、"))）。")
                .supportText()
        }
        if !bulletin.articles.isEmpty {
            if choose == nil {
                Section("教材の設定") {
                    LevelPicker(level: $level)
                    Picker("フレーズ数", selection: $count) {
                        ForEach([3, 5, 10], id: \.self) { n in Text("\(n) 問").tag(n) }
                    }
                    if let client = study.client, client.consentGranted {
                        Text("選んだ見出しと掲載情報を\(client.providerName)に送り、要点・重要語・例文を作ります。記事本文は取得しません。").supportText()
                    } else {
                        Text("教材を作るには、設定でAIへの送信を許可してください。").supportText()
                    }
                }.disabled(progress != nil)
            }
            Section("過去7日間の見出し・日本時間") {
                ForEach(bulletin.articles) { article in
                    VStack(alignment: .leading, spacing: 9) {
                        Text(article.topic).font(.caption.bold()).foregroundStyle(Color.brand)
                        Text(article.title).font(.headline)
                        if let link = article.link {
                            Link(destination: link) {
                                Label(article.source, systemImage: "arrow.up.right.square")
                            }.buttonStyle(.borderless)
                        }
                        Text("掲載 \(NewsArticle.dateLabel(article.publishedAt))　取得 \(NewsArticle.dateLabel(article.fetchedAt))")
                            .supportText()
                        if let choose {
                            Button("この見出しで英会話") {
                                choose(article)
                                dismiss()
                            }.buttonStyle(ActionStyle(primary: false))
                        } else {
                            Button("教材を作成・保存") { generate(article) }
                                .buttonStyle(ActionStyle(primary: false))
                                .disabled(study.client?.consentGranted != true)
                        }
                    }.padding(.vertical, 5)
                }
            }.disabled(progress != nil)
        }
    }

    private func search(_ action: NewsAction) {
        guard progress == nil, let client = study.client else { return }
        message = ""
        progress = Task { @MainActor in
            defer { progress = nil }
            do {
                let result = try await client.news(action)
                try Task.checkCancellation()
                feed = result
                if case .read = action { keywords = result.registered.joined(separator: "、") }
                if case .clear = action { keywords = ""; publicSearch = false }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func generate(_ article: NewsArticle) {
        guard progress == nil, let client = study.client else { return }
        message = ""
        progress = Task { @MainActor in
            defer { progress = nil }
            do {
                let result = try await client.generate(topic: "", level: level.rawValue, count: count,
                                                       style: "business", news: article)
                try Task.checkCancellation()
                var deck = Deck(id: UUID().uuidString, title: result.title, phrases: result.phrases)
                deck.news = article
                deck.category = article.topic
                deck.summary = result.summary
                study.data.custom.insert(deck, at: 0)
                study.select(deck.id, audio: audio)
                dismiss()
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}
