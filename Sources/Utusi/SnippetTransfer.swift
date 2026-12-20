import AppKit
import UniformTypeIdentifiers
import UtusiCore

/// スニペットの読み込みと書き出しの画面（SPEC 4.8）。結果の文を返し、やめた時は nil を返す
enum SnippetTransfer {
    static func importFile(into store: Store) -> String? {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.json]
        open.message = "スニペットのファイル（JSON）を選んでください"
        open.prompt = "読み込む"
        guard open.runModal() == .OK, let url = open.url else { return nil }

        let contents: SnippetFile.Contents
        let new: [SnippetFile.Entry]
        do {
            contents = try SnippetFile.read(Data(contentsOf: url))
            new = try store.unregistered(contents.entries)
        } catch is SnippetFile.ReadError {
            return "読み込めませんでした。utusi か Raycast で書き出した JSON ファイルを選んでください"
        } catch {
            return "ファイルを読み込めませんでした"
        }
        guard !new.isEmpty else {
            return contents.entries.isEmpty ? "読み込めるスニペットがありませんでした" : "すべて登録済みのため、追加するスニペットはありませんでした"
        }

        let alert = NSAlert()
        alert.messageText = "\(new.count)件のスニペットを登録しますか？"
        alert.informativeText = notes(contents, new: new).joined(separator: "\n")
        alert.addButton(withTitle: "登録")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        do {
            return "\(try store.importSnippets(new))件のスニペットを登録しました"
        } catch {
            return "登録できませんでした。スニペットは追加されていません"
        }
    }

    static func notes(_ contents: SnippetFile.Contents, new: [SnippetFile.Entry]) -> [String] {
        let registered = contents.entries.count - new.count
        let placeholders = new.filter { SnippetFile.hasPlaceholder($0.body) }.count
        var notes: [String] = []
        if registered > 0 { notes.append("・登録済みの\(registered)件は飛ばします") }
        if contents.invalidCount > 0 { notes.append("・名前か本文がない\(contents.invalidCount)件は読み込みません") }
        if placeholders > 0 { notes.append("・\(placeholders)件に含まれる {date} などの変数は、ただの文字として登録します") }
        if contents.keywordCount > 0 { notes.append("・キーワードは読み込みません") }
        return notes
    }

    static func exportFile(from store: Store) -> String? {
        do {
            let snippets = try store.snippets()
            guard !snippets.isEmpty else { return "書き出すスニペットがありません" }
            let data = try SnippetFile.write(snippets)
            let save = NSSavePanel()
            save.allowedContentTypes = [.json]
            save.nameFieldStringValue = "utusi-snippets-\(Date().formatted(.iso8601.year().month().day())).json"
            save.message = "ファイルは暗号化されません。保管場所に注意してください"
            save.prompt = "書き出す"
            guard save.runModal() == .OK, let url = save.url else { return nil }
            try data.write(to: url, options: .atomic)
            return "\(snippets.count)件のスニペットを書き出しました"
        } catch {
            return "書き出せませんでした"
        }
    }
}
