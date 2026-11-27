import SwiftUI
import Observation
import OpenBookCore

// Every context pushes the same value routes into the home's NavigationStack.
enum AppRoute: Hashable {
    case myProfile, followRequests, person(String), mention(PostMention), hashtag(PostHashtag), post(String), people(String, Relationship)
}

@MainActor @Observable
final class AppNavigation {
    var path: [AppRoute] = []
}
