import Foundation
import XCTest
@testable import Eigozuke

final class NewsTests: XCTestCase {
    private func article(link: String = "https://news.example.org/1") -> NewsArticle {
        NewsArticle(id: "source-one", title: "金融業界の動き", source: "経済新聞",
                    publishedAt: "2026-06-15T20:00:00.000Z", fetchedAt: "2026-06-15T21:00:00Z",
                    url: link, topic: "金融")
    }

    func testDateLabelsAndSourceLinks() {
        XCTAssertEqual(NewsArticle.dateLabel(article().publishedAt), "2026/6/16 05:00")
        XCTAssertEqual(NewsArticle.dateLabel(article().fetchedAt), "2026/6/16 06:00")
        XCTAssertEqual(NewsArticle.dateLabel("bad"), "日時不明")
        XCTAssertEqual(article().link?.absoluteString, article().url)
        for url in ["http://news.example.org/", "javascript:alert(1)", "https://user@news.example.org",
                    "https://localhost", "https://127.0.0.1", "https://host.local/"] {
            XCTAssertNil(article(link: url).link)
        }
    }

    func testNewsAndDeckMetadataPersistWithoutAClip() throws {
        var deck = Deck(id: "press", title: "ニュース", phrases: Lessons.basics)
        deck.news = article()
        deck.category = "金融"
        deck.summary = "見出しを使って意見を述べる練習"
        let restored = try JSONDecoder().decode(Deck.self, from: JSONEncoder().encode(deck))
        XCTAssertEqual(restored.news, article())
        XCTAssertEqual(restored.summary, deck.summary)
    }

    func testReadingAndClearingNeverSendSearchTerms() throws {
        func encoded(_ request: NewsAction) throws -> [String: Any] {
            let data = try JSONEncoder().encode(request)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        XCTAssertEqual(try encoded(.read).count, 1)
        XCTAssertEqual(try encoded(.clear).count, 1)
        let update = try encoded(.refresh(["金融", "SMBC"]))
        XCTAssertEqual(update["action"] as? String, "refresh")
        XCTAssertEqual(update["topics"] as? [String], ["金融", "SMBC"])
        XCTAssertEqual(update["publicSearch"] as? Bool, true)
        XCTAssertEqual(try encoded(.save(["金融"]))["action"] as? String, "save")
    }

    func testAIResponseContractAndLegacyGrade() throws {
        let old = Data(#"{"correct":true,"feedback":"Good."}"#.utf8)
        let grade = try JSONDecoder().decode(AIGrade.self, from: old)
        XCTAssertNil(grade.correction)
        let data = Data(#"{"text":"Hello!","hint":"挨拶","example":"Hi!","correct":null,"correction":"","review":""}"#.utf8)
        let first = try JSONDecoder().decode(AICoaching.self, from: data)
        XCTAssertNil(first.correct)
        XCTAssertEqual(first.example, "Hi!")
        let info = Data(#"{"provider":"kimi","openAIReady":true,"textReady":true,"day":"2026-06-16","used":6,"limit":100}"#.utf8)
        let status = try JSONDecoder().decode(AIUsage.self, from: info)
        XCTAssertTrue(status.providerName.contains("Kimi"))
        XCTAssertNil(status.estimate)
    }
}
