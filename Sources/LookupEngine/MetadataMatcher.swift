import Foundation

public enum MetadataMatcher {
    private static let undesirableKeywords: [String] = [
        "karaoke", "tribute", "ringtone", "8-bit", "lullaby", "made famous by",
        "originally performed by", "instrumental version", "cover version", "piano version",
        "workout", "top 100", "hits 20", "best of 20", "summer hits", "party hits",
        "greatest hits", "compilation", "now that's what i call", "club hits", "mega mix",
        "tik tok", "tiktok", "sped up", "slowed + reverb"
    ]

    /// Normalizes Latin & Cyrillic text for fuzzy matching
    public static func normalize(_ input: String) -> String {
        var s = input.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))

        // Remove parenthetical suffixes like (feat. ...), [Remastered], etc. for base comparison
        s = s.replacingOccurrences(of: #"[\(\[].*?[\)\]]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b(?:feat|ft|featuring|prod|with)\.?\b.*"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Computes 0.0...1.0 similarity combining token Jaccard + Levenshtein ratio
    public static func stringSimilarity(_ a: String, _ b: String) -> Double {
        let na = normalize(a)
        let nb = normalize(b)
        if na.isEmpty && nb.isEmpty { return 0.0 }
        if na.isEmpty || nb.isEmpty { return 0.0 }
        if na == nb { return 1.0 }

        // Containment check
        if na.contains(nb) || nb.contains(na) {
            let ratio = Double(min(na.count, nb.count)) / Double(max(na.count, nb.count))
            return 0.72 + 0.25 * ratio
        }

        let tokensA = Set(na.split(separator: " ").map(String.init))
        let tokensB = Set(nb.split(separator: " ").map(String.init))
        let intersection = tokensA.intersection(tokensB).count
        let union = tokensA.union(tokensB).count
        let jaccard = union > 0 ? Double(intersection) / Double(union) : 0.0

        let lev = levenshteinRatio(na, nb)
        return max(jaccard * 0.65 + lev * 0.35, lev * 0.9)
    }

    public static func score(
        candidate: SearchCandidate,
        query: ParsedTrackQuery,
        trackDuration: TimeInterval
    ) -> Double {
        let titleSim = stringSimilarity(query.title, candidate.metadata.title)
        let artistSim: Double
        if !query.artist.isEmpty {
            artistSim = stringSimilarity(query.artist, candidate.metadata.artist)
        } else {
            // If artist wasn't known in filename, test if query text contains candidate artist
            let qNorm = normalize(query.title)
            let aNorm = normalize(candidate.metadata.artist)
            artistSim = (!aNorm.isEmpty && qNorm.contains(aNorm)) ? 0.85 : 0.55
        }

        var score: Double
        if !query.artist.isEmpty {
            score = titleSim * 0.52 + artistSim * 0.36
        } else {
            score = titleSim * 0.75 + artistSim * 0.13
        }

        // Duration match bonus / penalty (up to +0.12 / -0.18)
        if trackDuration > 10, let candDur = candidate.duration, candDur > 10 {
            let diff = abs(trackDuration - candDur)
            if diff <= 2.5 {
                score += 0.12
            } else if diff <= 6.0 {
                score += 0.08
            } else if diff <= 14.0 {
                score += 0.03
            } else if diff > 35.0 {
                score -= 0.18
            } else if diff > 20.0 {
                score -= 0.08
            }
        } else {
            score += 0.04 // neutral when duration unavailable
        }

        // Album hint match boost
        if !query.albumHint.isEmpty && !candidate.metadata.album.isEmpty {
            let albumSim = stringSimilarity(query.albumHint, candidate.metadata.album)
            if albumSim > 0.75 {
                score += 0.09
            } else if albumSim > 0.45 {
                score += 0.04
            }
        }

        // Artwork availability slight tiebreaker
        if candidate.artworkURL != nil {
            score += 0.02
        }

        // Penalize compilations / karaoke / tributes unless the query itself asks for them
        let queryLower = (query.title + " " + query.artist + " " + query.albumHint).lowercased()
        let candLower = (candidate.metadata.title + " " + candidate.metadata.album + " " + candidate.metadata.artist).lowercased()

        if candidate.isCompilation && !queryLower.contains("hits") && !queryLower.contains("compilation") {
            score -= 0.10
        }

        for bad in undesirableKeywords {
            if candLower.contains(bad) && !queryLower.contains(bad) {
                score -= 0.22
                break
            }
        }

        // Penalize remix / live / acoustic mismatch if original query doesn't mention it
        let versionTags = ["remix", "live", "acoustic", "instrumental", "acapella", "demo", "radio edit"]
        for tag in versionTags {
            let inQuery = queryLower.contains(tag)
            let inCand = candLower.contains(tag)
            if inCand && !inQuery {
                score -= 0.12
            } else if inQuery && inCand {
                score += 0.06
            }
        }

        return min(max(score, 0.0), 1.0)
    }

    private static func levenshteinRatio(_ s1: String, _ s2: String) -> Double {
        let a = Array(s1)
        let b = Array(s2)
        let n = a.count
        let m = b.count
        if n == 0 || m == 0 { return 0.0 }
        // Guard against huge strings
        if n > 120 || m > 120 { return 0.0 }

        var prev = Array(0...m)
        var curr = [Int](repeating: 0, count: m + 1)

        for i in 1...n {
            curr[0] = i
            for j in 1...m {
                let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[m]
        return 1.0 - (Double(dist) / Double(max(n, m)))
    }
}
