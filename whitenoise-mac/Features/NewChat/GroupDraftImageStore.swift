//
//  GroupDraftImageStore.swift
//  whitenoise-mac
//
//  The New group draft's picture, held for the account's compose flow.
//

import Foundation
import Observation

/// The picture the New group draft founds its group with.
///
/// Owned by `AccountScope`, so it lives exactly as long as the account's compose flow: hiding the
/// sidebar unmounts the drawer that shows the composer, but the draft's name and members live
/// outside that view, and its picture has to as well. An account switch replaces the scope and
/// drops the picture with it.
///
/// It is kept between the members and name panes, and dropped once the composer leaves the group
/// flow: closed (on Create, on cancel, on the account switch that closes it) or back on its first
/// pane, which is also where New Chat restarts a draft.
@MainActor
@Observable
final class GroupDraftImageStore {
    var image: GroupDraftImage?

    init(image: GroupDraftImage? = nil) {
        self.image = image
    }

    /// Applies the clearing rules to the composer's current state. Called whenever the composer
    /// opens or closes, whenever its pane changes, and when the drawer comes back on screen, since
    /// a composer closed while the drawer was gone is a change the drawer never saw.
    func sync(isComposerVisible: Bool, pane: ComposePane) {
        if !isComposerVisible || pane == .newChat {
            image = nil
        }
    }
}
