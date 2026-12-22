import Foundation
import Testing
@testable import iWatch

struct MediaPosterGridSizingTests {
    @Test
    func sideToolbarKeepsThreePostersWhenTheyFit() {
        #expect(MediaPosterGridSizing.compactWidth(
            availableWidth: 336, hasSideToolbar: true, usesAccessibilitySize: false
        ) == 104)
        #expect(MediaPosterGridSizing.compactWidth(
            availableWidth: 288, hasSideToolbar: true, usesAccessibilitySize: false
        ) == 88)
    }

    @Test
    func retainsAdaptiveGridWhenThreeCompactPostersWouldBeTooSmallOrUnnecessary() {
        let widths: [CGFloat] = [0, 287, 354, 645]
        for width in widths {
            #expect(MediaPosterGridSizing.compactWidth(
                availableWidth: width, hasSideToolbar: true, usesAccessibilitySize: false
            ) == nil)
        }
    }

    @Test
    func ordinaryToolbarsAndAccessibilityTextDoNotUseCompactPosters() {
        #expect(MediaPosterGridSizing.compactWidth(
            availableWidth: 336, hasSideToolbar: false, usesAccessibilitySize: false
        ) == nil)
        #expect(MediaPosterGridSizing.compactWidth(
            availableWidth: 336, hasSideToolbar: true, usesAccessibilitySize: true
        ) == nil)
    }
}

struct ServiceProviderGridSizingTests {
    @Test
    func addsColumnsWithUsableWidthWithoutChangingTheFoldedGrid() {
        #expect(ServiceProviderGridSizing.columnCount(availableWidth: 375, usesAccessibilitySize: false) == 4)
        #expect(ServiceProviderGridSizing.columnCount(availableWidth: 461, usesAccessibilitySize: false) == 4)
        #expect(ServiceProviderGridSizing.columnCount(availableWidth: 462, usesAccessibilitySize: false) == 5)
        #expect(ServiceProviderGridSizing.columnCount(availableWidth: 650, usesAccessibilitySize: false) == 7)
        #expect(ServiceProviderGridSizing.columnCount(availableWidth: 850, usesAccessibilitySize: false) == 9)
    }

    @Test
    func accessibilityTextKeepsTwoColumnsAtEveryWidth() {
        let widths: [CGFloat] = [375, 650, 850]
        for width in widths {
            #expect(ServiceProviderGridSizing.columnCount(availableWidth: width, usesAccessibilitySize: true) == 2)
        }
    }
}
