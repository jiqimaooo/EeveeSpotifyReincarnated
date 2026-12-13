import Foundation

struct GitHubHelper {
    private let apiUrl = "https://api.github.com"

    static let shared = GitHubHelper()

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private func perform(_ path: String) async throws -> Data {
        guard let url = URL(string: "\(apiUrl)\(path)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            throw URLError(.badServerResponse)
        }

        return data
    }

    private func getLatestReleaseFromWeb() async throws -> GitHubRelease {
        guard let url = URL(string: "https://github.com/\(EeveeSpotify.repoSlug)/releases/latest") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            throw URLError(.badServerResponse)
        }

        if let release = try? makeDecoder().decode(GitHubRelease.self, from: data),
           !release.tagName.isEmpty {
            return release
        }

        if let components = response.url?.pathComponents,
           components.count >= 2,
           components[components.count - 2] == "tag" {
            let tag = components[components.count - 1]
            if !tag.isEmpty && tag != "latest" {
                return GitHubRelease(tagName: tag)
            }
        }

        throw URLError(.cannotParseResponse)
    }

    func getLatestRelease() async throws -> GitHubRelease {
        // Prefer the web latest-release endpoint to avoid GitHub API 60 req/hr anonymous rate limits.
        if let release = try? await getLatestReleaseFromWeb() {
            return release
        }
        let data = try await perform("/repos/\(EeveeSpotify.repoSlug)/releases/latest")
        return try makeDecoder().decode(GitHubRelease.self, from: data)
    }

    func getUser(_ username: String) async throws -> GitHubUser {
        guard let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw URLError(.badURL)
        }
        let data = try await perform("/users/\(encoded)")
        return try makeDecoder().decode(GitHubUser.self, from: data)
    }

    func getContributors() async throws -> [GitHubUser] {
        let data = try await perform("/repos/\(EeveeSpotify.repoSlug)/contributors")
        return try makeDecoder().decode([GitHubUser].self, from: data)
    }

    func getEeveeContributorSections() async throws -> [EeveeContributorSection] {
        guard let encodedBranch = GeneratedConfig.branchName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(
                string: "https://raw.githubusercontent.com/\(EeveeSpotify.repoSlug)/refs/heads/\(encodedBranch)/contributors.json"
              ) else {
            throw URLError(.badURL)
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        return try makeDecoder().decode([EeveeContributorSection].self, from: data)
    }
}
