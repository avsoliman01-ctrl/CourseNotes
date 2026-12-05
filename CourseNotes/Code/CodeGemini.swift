import CoreGraphics
import Foundation
import ImageIO
import Security

/// Reads handwritten code with Google's Gemini API, using your own API key (Google AI Studio's free
/// tier needs no billing account).
///
/// Gemini gets the lassoed handwriting as an image together with what on-device recognition read
/// (after autocorrect), so it sees the strokes themselves and also knows where the lines are. It can
/// work out what a misread name was from the rest of the code (`TUO` between `EVSYS_MUX_` and
/// `_OVF_gc` is the timer `TCC0`), which no character-by-character fix can.
///
/// Nothing is sent unless Gemini is switched on in Settings and a key is saved. On the free tier
/// Google may use what is sent to improve its products.
enum CodeGemini {
    /// How faithfully Gemini copies the handwriting.
    enum Mode: String, CaseIterable, Identifiable {
        /// Exactly what is written, the writer's own misspellings and bugs included.
        case asWritten
        /// What the writer meant: misspelled names and missing punctuation fixed.
        case fixMistakes

        var id: String { rawValue }

        var title: String {
            switch self {
            case .asWritten: "As Written"
            case .fixMistakes: "Fix Mistakes"
            }
        }
    }

    struct Model: Identifiable, Hashable {
        let id: String
        let name: String
    }

    /// Models on the Gemini API's free tier that read images.
    static let models: [Model] = [
        Model(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen"),
        Model(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash"),
        Model(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite")
    ]
    static let defaultModel = "gemini-4-hydrogen"
    static let keyPageURL = URL(string: "https://aistudio.google.com/apikey")!

    enum Failure: LocalizedError {
        case noKey
        case badKey
        case limit(String)
        case blocked(String)
        case empty
        case server(Int, String)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .noKey: "Add your Gemini API key in Settings › Code Notes › Gemini."
            case .badKey: "Gemini didn't accept the API key. Check it in Settings › Code Notes › Gemini."
            case .limit(let message): "Gemini's free limit is used up for now. Try again later, or choose Flash-Lite in Settings, which allows more requests. (\(message))"
            case .blocked(let reason): "Gemini didn't answer (\(reason))."
            case .empty: "Gemini returned no code."
            case .server(let status, let message): "Gemini failed (\(status)): \(message)"
            case .network(let message): "Couldn't reach Gemini: \(message)"
            }
        }
    }

    // MARK: Reading code

    /// The code in `image`, as Gemini reads it. `onDevice` is the on-device result, sent as a hint.
    static func read(image: CGImage, onDevice: String, language: CodeLanguage, mode: Mode,
                     model: String, apiKey: String, indentWidth: Int) async throws -> String {
        guard !apiKey.isEmpty else { throw Failure.noKey }
        guard let png = pngData(image, maxSide: 2048) else { throw Failure.empty }
        let parts: [[String: Any]] = [
            ["inline_data": ["mime_type": "image/png", "data": png.base64EncodedString()]],
            ["text": prompt(onDevice: onDevice, language: language, mode: mode, indentWidth: indentWidth)]
        ]
        let text = try await generate(parts: parts, system: systemInstruction, model: model, apiKey: apiKey,
                                      thinking: model.contains("lite") ? "low" : "medium")
        let code = cleaned(text, indentWidth: indentWidth)
        guard !code.isEmpty else { throw Failure.empty }
        return code
    }

    /// Sends a tiny request to check that the key works with the model.
    static func check(apiKey: String, model: String) async throws {
        _ = try await generate(parts: [["text": "Reply with the word OK."]], system: nil, model: model,
                               apiKey: apiKey, thinking: "low")
    }

    static let systemInstruction = """
        You turn images of handwritten source code into text. The code was written with a stylus on a \
        note page and selected with a lasso. Handwriting habits to expect: braces drawn as a square \
        bracket with a short tick at its middle, zeros written with a slash, `//` that looks like `ll` \
        or `11`, `/*` that looks like `1*` or `I#`, and `|` that looks like `I` or `l`. Keep comments \
        as comments, and keep every written line, in order, adding nothing that isn't written. Reply \
        with the code only: no Markdown fences, no explanations.
        """

    static func prompt(onDevice: String, language: CodeLanguage, mode: Mode, indentWidth: Int) -> String {
        let task: String
        switch mode {
        case .asWritten:
            task = """
                Transcribe exactly what is written. Keep the writer's own spelling of names and comments, \
                even where it looks like a mistake, and don't fix bugs. Where the handwriting is hard to \
                read, decide from the language, the libraries the code uses (for example register and \
                constant names from device headers) and the rest of the code.
                """
        case .fixMistakes:
            task = """
                Write the code the writer meant: correct misspelled library, register and constant names, \
                misspelled words in comments, and missing punctuation such as semicolons. Keep the \
                writer's structure, own names, comments and logic, and don't add anything new.
                """
        }
        let hint = onDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = "The image shows handwritten \(language.displayName) code. \(task)\n"
        if !hint.isEmpty {
            text += """

                An on-device recognizer read it as below. Its characters are often wrong, but its line \
                breaks usually follow the handwriting. Use it as a hint; the image decides.

                <<<
                \(hint)
                >>>

                """
        }
        text += "\nIndent with \(max(1, indentWidth)) spaces per level and use the usual spacing for \(language.displayName)."
        return text
    }

    /// Removes Markdown fences and stray blank lines, and turns tabs into spaces.
    static func cleaned(_ text: String, indentWidth: Int) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: String(repeating: " ", count: max(1, indentWidth)))
            .components(separatedBy: "\n")
            .map { String($0.reversed().drop { $0 == " " }.reversed()) }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        if lines.first?.hasPrefix("```") == true {
            lines.removeFirst()
            if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Request

    private static func generate(parts: [[String: Any]], system: String?, model: String, apiKey: String,
                                 thinking: String?) async throws -> String {
        guard !apiKey.isEmpty else { throw Failure.noKey }
        let name = model.trimmingCharacters(in: .whitespaces).isEmpty ? defaultModel : model
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent") else {
            throw Failure.server(0, "Unknown model \(name)")
        }
        var body: [String: Any] = ["contents": [["role": "user", "parts": parts]]]
        if let system {
            body["system_instruction"] = ["parts": [["text": system]]]
        }
        if let thinking {
            body["generationConfig"] = ["thinkingConfig": ["thinkingLevel": thinking]]
        }
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: request)
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        let (data, response) = result
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            let error = json?["error"] as? [String: Any]
            let message = error?["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: status)
            // A model that doesn't take a thinking level: ask again without one.
            if status == 400, thinking != nil, message.localizedCaseInsensitiveContains("thinking") {
                return try await generate(parts: parts, system: system, model: model, apiKey: apiKey, thinking: nil)
            }
            switch status {
            case 401, 403: throw Failure.badKey
            case 400 where message.localizedCaseInsensitiveContains("API key"): throw Failure.badKey
            case 429: throw Failure.limit(message)
            default: throw Failure.server(status, message)
            }
        }
        if let feedback = json?["promptFeedback"] as? [String: Any], let reason = feedback["blockReason"] as? String {
            throw Failure.blocked(reason)
        }
        guard let candidate = (json?["candidates"] as? [[String: Any]])?.first else { throw Failure.empty }
        let content = candidate["content"] as? [String: Any]
        let text = ((content?["parts"] as? [[String: Any]]) ?? [])
            .filter { ($0["thought"] as? Bool) != true }
            .compactMap { $0["text"] as? String }
            .joined()
        if text.isEmpty, let reason = candidate["finishReason"] as? String, reason != "STOP" {
            throw Failure.blocked(reason)
        }
        return text
    }

    /// PNG of `image`, scaled down so its longer side is at most `maxSide` pixels.
    static func pngData(_ image: CGImage, maxSide: CGFloat) -> Data? {
        var source = image
        let longest = CGFloat(max(image.width, image.height))
        if longest > maxSide {
            let factor = maxSide / longest
            let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
            let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return nil }
            source = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, source, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// The Gemini API key, kept in the iPad's Keychain (never in the library folder or backups).
enum GeminiKey {
    private static let service = "CourseNotes.Gemini"
    private static let account = "api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete()
            return true
        }
        let data = Data(trimmed.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecSuccess { return true }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
