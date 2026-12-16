import Foundation
import Testing
@testable import HardwareKit

@Test func readsLights() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lights-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(Backlight.screen(in: root.path) == nil)
    #expect(Backlight.keyboard(in: root.path) == nil)
    func add(_ light: String, _ files: [String: String]) throws {
        let folder = root.appendingPathComponent(light)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files {
            try Data((text + "\n").utf8).write(to: folder.appendingPathComponent(name))
        }
    }
    try add("backlight/a_raw", ["type": "raw", "brightness": "10", "max_brightness": "20"])
    try add("backlight/b_firmware", ["type": "firmware", "brightness": "50", "max_brightness": "200"])
    try add("leds/input3::capslock", ["brightness": "0", "max_brightness": "1"])
    try add("leds/tpacpi::kbd_backlight", ["brightness": "1", "max_brightness": "2"])
    var screen = try #require(Backlight.screen(in: root.path))
    #expect(screen.name == "b_firmware")
    #expect(screen.level == 0.25)
    screen.level = 0
    #expect(screen.brightness == 2)
    screen.level = 3
    #expect(screen.brightness == 200)
    var keyboard = try #require(Backlight.keyboard(in: root.path))
    #expect(keyboard.subsystem == "leds" && keyboard.level == 0.5)
    keyboard.level = 0
    #expect(keyboard.brightness == 0)
}
