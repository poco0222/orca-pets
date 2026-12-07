import Foundation
import MikoPetCore
import Testing

@Suite("Settings presentation")
struct SettingsPresentationTests {
    @Test func previewPrefersRightThenLeftAndFitsSmallDisplay() {
        let screen = CGRect(x: -1280, y: 40, width: 1280, height: 800)
        let size = CGSize(width: 300, height: 360)
        for x in [-1250, -750, -600] {
            let parent = CGRect(x: x, y: 100, width: 600, height: 500)
            let frame = PreviewWindowPlacement.initialFrame(beside: parent, size: size, in: screen)
            #expect(screen.contains(frame))
            if screen.maxX - parent.maxX >= 312 { #expect(frame.minX == parent.maxX + 12) }
            else if parent.minX - screen.minX >= 312 { #expect(frame.maxX == parent.minX - 12) }
        }
        let small = CGRect(x: 1400, y: 0, width: 220, height: 180)
        #expect(PreviewWindowPlacement.initialFrame(beside: small, size: size, in: small) == small)
    }

    @Test func bilingualSettingsLabelsAndHelp() {
        let zh = AppStrings(language: .zhHans), en = AppStrings(language: .en)
        for label in SettingsText.allCases {
            #expect(!zh[label].isEmpty && !en[label].isEmpty && zh[label] != en[label])
        }
        #expect(zh[.openSettings] == "设置…" && en[.endPreview] == "Close Preview Window")
    }
}
