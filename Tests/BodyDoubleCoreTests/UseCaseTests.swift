import Testing
@testable import BodyDoubleCore

@Test func builtInUseCasesCoverCommonAppsAndSites() {
    #expect(UseCase.builtIn(for: "Xcode") == .coding)
    #expect(UseCase.builtIn(for: "Code") == .coding)
    #expect(UseCase.builtIn(for: "old.reddit.com") == .entertainment)
    #expect(UseCase.builtIn(for: "x.com") == .entertainment)
    #expect(UseCase.builtIn(for: "Slack") == .communication)
    #expect(UseCase.builtIn(for: "arxiv.org") == .research)
    #expect(UseCase.builtIn(for: "Finder") == .admin)
    #expect(UseCase.builtIn(for: "some-unknown-thing.io") == nil)
}
