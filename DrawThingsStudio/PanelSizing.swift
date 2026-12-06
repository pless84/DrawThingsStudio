//
//  PanelSizing.swift
//  DrawThingsStudio
//
//  Maps a comic panel's size hint to generation dimensions (multiples of 64).
//

import Foundation
import CoreGraphics

enum PanelSizing {
    /// Single source of truth for page dimensions in inches (ruling R1).
    static func pageInches(for project: StoryProject) -> CGSize {
        switch project.comicPageSize {
        case "a4": return CGSize(width: 8.27, height: 11.69)
        default: return CGSize(width: 6.625, height: 10.25)
        }
    }

    /// Page width / height.
    static func pageAspect(for project: StoryProject) -> Double {
        let size = pageInches(for: project)
        return Double(size.width / size.height)
    }

    /// Panel width / height for a hint (nil or unknown = full page).
    static func aspect(forHint hint: String?, pageAspect: Double) -> Double {
        switch hint {
        case "half": return 4.0 / 3.0
        case "quarter": return 1.0
        case "wide": return 2.5
        default: return pageAspect
        }
    }

    /// Dimensions for a panel: longest side = project's longest output side (snapped to 64),
    /// other side derived from the aspect and snapped to the nearest multiple of 64, min 256.
    static func dimensions(forHint hint: String?, project: StoryProject) -> (width: Int, height: Int) {
        let a = aspect(forHint: hint, pageAspect: pageAspect(for: project))
        let long = Double(snap(Double(max(project.outputWidth, project.outputHeight))))
        if a >= 1 {
            return (Int(long), snap(long / a))
        } else {
            return (snap(long * a), Int(long))
        }
    }

    private static func snap(_ value: Double) -> Int {
        max(256, Int((value / 64).rounded()) * 64)
    }
}
