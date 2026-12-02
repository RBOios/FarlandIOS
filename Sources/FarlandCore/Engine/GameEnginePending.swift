// GameEngine conformance to `EventVmHost`. All temporary stubs have been replaced by real code (the last ones,
// sfx and the sprite / face caches, live in GameEngine+Assets.swift). Kept as the single place that declares the conformance.

import Foundation

extension GameEngine: EventVmHost {}
