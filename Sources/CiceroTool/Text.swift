import CiceroCommands
import CiceroCore
import Foundation

enum Text {
    static func string(_ value: JSON?) -> String? {
        if case .string(let text) = value { return clean(text) }
        return nil
    }

    static func long(_ value: JSON?) -> String? {
        if case .string(let text) = value { return clean(text, lines: true) }
        return nil
    }

    // Security: a font's names and texts can hold escape sequences that rename the terminal window, hide text or forge lines.
    static func clean(_ text: String, lines: Bool = false) -> String {
        var result = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A where lines: if previous != "\r" { result.append("\n") }
            case 0x0D where lines: result.append("\n")
            case 0x09, 0x0A, 0x0D: result.append(" ")
            case 0x00...0x1F, 0x7F...0x9F, 0x202A...0x202E, 0x2066...0x2069: result.append("\u{FFFD}")
            default: result.append(scalar)
            }
            previous = scalar
        }
        return String(result)
    }

    static func int(_ value: JSON?) -> Int? {
        switch value {
        case .int(let number): number
        case .double(let number) where number.isFinite && abs(number) < 1e15: Int(number)
        default: nil
        }
    }

    static func bool(_ value: JSON?) -> Bool? {
        if case .bool(let flag) = value { return flag }
        return nil
    }

    static func array(_ value: JSON?) -> [JSON] {
        if case .array(let values) = value { return values }
        return []
    }

    static func strings(_ value: JSON?) -> [String] {
        array(value).compactMap(string)
    }

    static func number(_ value: Int) -> String { value.plain }

    static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(number(count)) \(count == 1 ? one : many)"
    }

    static func date(_ value: JSON?) -> String? {
        guard let text = string(value), let date = try? Date(text, strategy: .iso8601) else { return nil }
        return date.formatted(date: .numeric, time: .shortened)
    }

    static func number(_ value: JSON?) -> String {
        switch value {
        case .int(let number): String(number)
        case .double(let number): number.isFinite && number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        default: ""
        }
    }

    static func table(_ rows: [[String]]) -> String {
        guard let columns = rows.map(\.count).max() else { return "" }
        let widths = (0..<columns).map { column in rows.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0 }
        return rows.map { row in
            row.enumerated().map { column, cell in
                guard column == row.count - 1 else { return cell + String(repeating: " ", count: max(0, widths[column] - cell.count)) }
                let indent = String(repeating: " ", count: widths.prefix(column).reduce(0, +) + 2 * column)
                return cell.replacingOccurrences(of: "\n", with: "\n" + indent)
            }.joined(separator: "  ")
        }.joined(separator: "\n")
    }

    // MARK: Families

    static func onOff(_ family: JSON?) -> String {
        guard let status = string(family?["status"]) else { return "" }
        switch status {
        case "appOnly": return "on in \(string(family?["app"]) ?? "an app")"
        case "active": return "on"
        case "inactive": return "off"
        case "partial": return "partly on"
        case "system": return "macOS"
        default: return status
        }
    }

    static func families(_ answer: JSON) -> String {
        let families = array(answer["families"])
        let total = int(answer["total"]) ?? families.count
        let offset = int(answer["offset"]) ?? 0
        guard !families.isEmpty else {
            return total == 0 ? "No families found." : "No families after the first \(number(total))."
        }
        let rows = families.map { family in
            let online = int(family["onlineOnlyFileCount"]) ?? 0
            return [string(family["name"]) ?? "", string(family["foundry"]) ?? "", string(family["class"]) ?? "",
                    plural(int(family["styleCount"]) ?? 0, "style", "styles"), onOff(family)]
                + (online == 0 ? [] : [plural(online, "font file", "font files") + " online only"])
        }
        var text = table(rows)
        let last = offset + families.count
        if families.count < total {
            text += "\n\nFamilies \(number(offset + 1))–\(number(last)) of \(number(total))."
            if last < total { text += " For more: --offset \(last)." }
        } else {
            text += "\n\n" + plural(total, "family", "families") + "."
        }
        return text
    }

    // MARK: status

    static func status(_ answer: JSON, style: String? = nil, allStyles: Bool = false) -> String {
        answer["familyCount"] != nil ? library(answer) : familyStatus(answer, style: style, allStyles: allStyles)
    }

    static func library(_ answer: JSON) -> String {
        var lines = [
            "\(plural(int(answer["familyCount"]) ?? 0, "family", "families")), \(plural(int(answer["styleCount"]) ?? 0, "style", "styles")); "
                + "\(number(int(answer["activeFamilyCount"]) ?? 0)) with a style on.",
        ]
        if let online = int(answer["onlineOnlyFileCount"]), online > 0 { lines.append("\(plural(online, "font file is", "font files are")) online only.") }
        if let scan = date(answer["lastScan"]) { lines.append("Last scanned \(scan).") }
        let hidden = strings(answer["hidden"]).compactMap { ["systemFonts": "system fonts", "adobeFonts": "Adobe Fonts", "proofingFonts": "fonts for proofing in Adobe apps"][$0] }
        if !hidden.isEmpty { lines.append("Hidden: \(hidden.joined(separator: ", ")).") }
        let locations = array(answer["locations"])
        lines.append("")
        lines.append(locations.isEmpty ? "No locations." : "Locations:")
        lines += locations.map { "  \(string($0["name"]) ?? "")  \(string($0["path"]) ?? "")" }
        let problems = array(answer["problems"])
        lines.append("")
        lines.append(problems.isEmpty ? "No problems." : "Problems:")
        for problem in problems {
            lines.append("  \(string(problem["message"]) ?? "")")
            lines += strings(problem["paths"]).map { "    \($0)" }
        }
        return lines.joined(separator: "\n")
    }

    private static let detailKeys = [
        "version", "released", "designer", "designerURL", "manufacturer", "manufacturerURL",
        "vendorID", "description", "copyright", "license", "licenseURL", "fsType", "coverage",
    ]

    static func familyStatus(_ answer: JSON, style requestedStyle: String? = nil, allStyles: Bool = false) -> String {
        var lines = [string(answer["name"]) ?? ""]
        if string(answer["name"]) != string(answer["id"]) { lines[0] += " (\(string(answer["id"]) ?? ""))" }
        var facts: [[String]] = []
        func add(_ label: String, _ value: String?) {
            if let value, !value.isEmpty { facts.append([label + ":", value]) }
        }
        add("Status", onOff(answer))
        add("Foundry", string(answer["foundry"]))
        if string(answer["manufacturer"]) != string(answer["foundry"]) { add("Manufacturer", string(answer["manufacturer"])) }
        add("Class", string(answer["class"]))
        add("Tags", strings(answer["tags"]).joined(separator: ", "))
        add("Folders", array(answer["folders"]).compactMap { string($0["name"]) }.joined(separator: ", "))
        add("Rating", int(answer["rating"]).map { String(repeating: "★", count: $0) })
        add("Added", date(answer["added"]))
        add("Released", int(answer["released"]).map(String.init))
        add("Version", string(answer["version"]))
        add("Designer", string(answer["designer"]))
        add("Designer URL", string(answer["designerURL"]))
        add("Manufacturer URL", string(answer["manufacturerURL"]))
        add("Vendor ID", string(answer["vendorID"]))
        add("Embedding", string(answer["fsType"]))
        add("Description", long(answer["description"]))
        add("License", long(answer["license"]))
        add("License URL", string(answer["licenseURL"]))
        add("Copyright", long(answer["copyright"]))
        add("Note", long(answer["note"]))
        add("Coverage", coverage(answer["coverage"]))
        lines.append(table(facts))
        let styles = array(answer["styles"])
        lines.append("")
        let onlineOnlyFiles = int(answer["onlineOnlyFileCount"]) ?? 0
        let online = onlineOnlyFiles == 0 ? "" : ", and " + plural(onlineOnlyFiles, "font file", "font files") + " online only"
        lines.append(plural(styles.count, "style", "styles") + online + ":")
        lines.append(table(styles.map { style in
            var on = onOff(style)
            if let from = string(style["activeFrom"]) { on += " (\(from)" + (strings(style["apps"]).isEmpty ? "" : ": " + strings(style["apps"]).joined(separator: ", ")) + ")" }
            return ["  " + (string(style["name"]) ?? ""), string(style["postScriptName"]) ?? "", on, string(style["path"]) ?? ""]
        }))
        let requestedFold = requestedStyle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for style in styles where allStyles
            || detailKeys.contains(where: { style[$0] != nil })
            || (requestedFold != nil && [string(style["name"]), string(style["postScriptName"])].contains { $0?.lowercased() == requestedFold }) {
            lines.append("")
            lines.append(string(style["name"]) ?? "")
            var details: [[String]] = []
            func detail(_ label: String, _ value: String?) {
                if let value, !value.isEmpty { details.append(["  " + label + ":", value]) }
            }
            detail("PostScript name", string(style["postScriptName"]))
            detail("Weight", int(style["weight"]).map(String.init))
            detail("Width", int(style["width"]).map(String.init))
            detail("Italic", bool(style["italic"]).map { $0 ? "yes" : "no" })
            detail("Path", string(style["path"]).map { path in
                let index = int(style["indexInFile"]) ?? 0
                return index > 0 ? "\(path) (font \(index + 1) in the file)" : path
            })
            detail("Other copies", strings(style["otherCopies"]).joined(separator: "\n"))
            detail("Axes", array(style["axes"]).map { axis in
                "\(string(axis["name"]) ?? "") \(number(axis["value"])) (\(number(axis["minimum"]))–\(number(axis["maximum"])))"
            }.joined(separator: ", "))
            detail("Version", string(style["version"]))
            detail("Released", int(style["released"]).map(String.init))
            detail("Designer", string(style["designer"]))
            detail("Designer URL", string(style["designerURL"]))
            detail("Manufacturer", string(style["manufacturer"]))
            detail("Manufacturer URL", string(style["manufacturerURL"]))
            detail("Vendor ID", string(style["vendorID"]))
            detail("Embedding", string(style["fsType"]))
            detail("Description", long(style["description"]))
            detail("License", long(style["license"]))
            detail("License URL", string(style["licenseURL"]))
            detail("Copyright", long(style["copyright"]))
            detail("Coverage", coverage(style["coverage"]))
            lines.append(table(details))
        }
        return lines.joined(separator: "\n")
    }

    static func coverage(_ coverage: JSON?) -> String? {
        guard let coverage else { return nil }
        var parts = [plural(int(coverage["characterCount"]) ?? 0, "character", "characters")]
        let largest = ["latin", "adobeLatin"].flatMap { strings(coverage["largest"]?[$0]) }
        if !largest.isEmpty { parts.append(largest.joined(separator: ", ")) }
        return parts.joined(separator: "; ")
    }

    // MARK: coverage

    static func coverageCheck(_ answer: JSON) -> String {
        let name = "\(string(answer["family"]) ?? "") \(string(answer["style"]) ?? "")"
        let what = string(answer["set"]).map { "the set \($0)" } ?? "the text"
        if bool(answer["covered"]) == true { return "\(name) has every character of \(what)." }
        let missing = array(answer["missing"])
        return "\(name) is missing \(plural(missing.count, "character", "characters")) of \(what):\n"
            + table(missing.map { ["  " + (string($0["character"]) ?? ""), string($0["unicode"]) ?? ""] })
    }

    // MARK: compare

    static func compare(_ answer: JSON) -> String {
        let samples = array(answer["samples"])
        var lines = ["Wrote \(string(answer["png"]) ?? "") (\(int(answer["width"]) ?? 0) × \(int(answer["height"]) ?? 0) pixels):"]
        lines.append(table(samples.map { sample in
            var row = ["  " + (string(sample["family"]) ?? ""), string(sample["style"]) ?? ""]
            let missing = array(sample["missing"]).compactMap { string($0["character"]) }
            if bool(sample["unreadable"]) == true {
                row.append(string(sample["path"]).map(Reachability.isOnlineOnly) == true ? "its file is online only, so it isn’t on this Mac" : "can’t read its file")
            } else if !missing.isEmpty {
                row.append("missing " + missing.joined(separator: " "))
            }
            return row
        }))
        if let title = string(answer["article"]?["title"]), let url = string(answer["article"]?["url"]) {
            lines.append("Text from Wikipedia: \(title), \(url)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: similar, features, document

    static func similar(_ answer: JSON) -> String {
        let families = array(answer["families"])
        let name = "\(string(answer["family"]) ?? "") \(string(answer["style"]) ?? "")"
        guard !families.isEmpty else { return "No families look like \(name)." }
        return "Most like \(name), the closest first:\n" + table(families.map {
            ["  " + (string($0["name"]) ?? ""), string($0["foundry"]) ?? "", string($0["class"]) ?? "", onOff($0)]
        })
    }

    static func features(_ answer: JSON) -> String {
        let groups = array(answer["groups"])
        let name = "\(string(answer["family"]) ?? "") \(string(answer["style"]) ?? "")"
        guard !groups.isEmpty else { return "\(name) has no features to turn on." }
        return groups.map { group in
            "\(string(group["name"]) ?? ""):\n" + table(array(group["features"]).map { ["  " + (string($0["tag"]) ?? ""), string($0["name"]) ?? ""] })
        }.joined(separator: "\n\n")
    }

    static func document(_ answer: JSON) -> String {
        let fonts = array(answer["fonts"])
        guard !fonts.isEmpty else { return "The document doesn’t list any fonts." }
        return table(fonts.map { font in
            let status = switch string(font["status"]) {
            case "active": "on"
            case "inactive": "off"
            case "onlineOnly": "online only"
            default: "missing"
            }
            return [string(font["name"]) ?? "", status + (bool(font["embedded"]) == true ? ", embedded" : "")]
        })
    }

    // MARK: export

    static func export(_ answer: JSON) -> String {
        var lines = ["Exported \(plural(int(answer["fileCount"]) ?? 0, "font file", "font files")) of \(plural(strings(answer["families"]).count, "family", "families")) to \(string(answer["path"]) ?? "")."]
        let failed = array(answer["failed"])
        if !failed.isEmpty {
            lines.append("Not exported:")
            lines += failed.map { "  " + [string($0["family"]), string($0["reason"])].compactMap(\.self).joined(separator: ": ") }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: list

    static func list(_ what: ListCommand.What, _ answer: JSON) -> String {
        switch what {
        case .families:
            return families(answer)
        case .tags:
            let tags = array(answer["tags"])
            if tags.isEmpty { return "No tags." }
            return table(tags.map { [string($0["name"]) ?? "", string($0["color"]) ?? "", familyCount($0)] })
        case .folders:
            let folders = array(answer["folders"])
            if folders.isEmpty { return "No folders." }
            return table(folders.map { [string($0["name"]) ?? "", familyCount($0) + (bool($0["smart"]) == true ? ", smart" : ""), string($0["id"]) ?? ""] })
        case .locations:
            let locations = array(answer["locations"])
            if locations.isEmpty { return "No locations." }
            return table(locations.map { [string($0["name"]) ?? "", string($0["path"]) ?? ""] })
        case .foundries:
            let foundries = array(answer["foundries"])
            if foundries.isEmpty { return "No foundries." }
            return table(foundries.map { [string($0["name"]) ?? "", plural(int($0["familyCount"]) ?? 0, "family", "families")] })
        case .languages:
            return table(array(answer["languages"]).map {
                [string($0["id"]) ?? "", string($0["name"]) ?? "", strings($0["scripts"]).joined(separator: ", ")]
            })
        case .coverage:
            return table(array(answer["coverage"]).map {
                [string($0["id"]) ?? "", string($0["name"]) ?? "", string($0["group"]) ?? "", plural(int($0["characterCount"]) ?? 0, "character", "characters")]
            })
        }
    }

    private static func familyCount(_ row: JSON) -> String {
        let count = plural(int(row["familyCount"]) ?? 0, "family", "families")
        guard let online = int(row["onlineOnlyFamilyCount"]), online > 0 else { return count }
        return "\(count) and \(number(online)) online only"
    }
}

// MARK: Changes

extension Text {
    static func stars(_ count: Int) -> String {
        count == 1 ? "1 star" : "\(count) stars"
    }

    static func changes(_ command: WriteCommand, _ answer: JSON) -> String {
        switch command {
        case .trash: return "Cicero is asking whether to move \(strings(answer["families"]).joined(separator: ", ")) to the Trash."
        case .importFrom: return "Choose what to import in Cicero."
        case .showConflicts: return "Cicero shows the conflicts."
        default: break
        }
        let (done, notDone): (String, String) = switch command {
        case .activate, .turnOn: ("Turned on", "Nothing to turn on")
        case .deactivate, .turnOff: ("Turned off", "Nothing to turn off")
        case .tagCreate: ("Made the tag", "There’s a tag called")
        case .tagAdd: ("Gave the tag to", "Had the tag already")
        case .tagRemove: ("Took the tag off", "Didn’t have the tag")
        case .tagColor: ("Changed the colour of", "The colour is that already")
        case .tagRename: ("Renamed the tag to", "The tag is called that already")
        case .tagDelete: ("Deleted", "")
        case .folderCreate, .smartFolderCreate: ("Made the folder", "There’s a folder called")
        case .folderAdd: ("Put in the folder", "In the folder already")
        case .folderRemove: ("Took out of the folder", "Not in the folder")
        case .folderMove: ("Moved the folder", "The folder is there already")
        case .locationAdd: ("Added the location", "It’s in a location already")
        case .trash, .importFrom, .showConflicts: ("", "")
        case .folderRename, .anyFolderRename: ("Renamed the folder to", "The folder is called that already")
        case .folderDelete, .anyFolderDelete: ("Deleted", "")
        case .rescan: ("Scanned", "")
        case .rate(_, 0): ("Took the rating off", "Had no rating")
        case .rate(_, let stars): ("Rated \(Text.stars(stars))", "Had \(Text.stars(stars)) already")
        case .note(_, _, true): ("Added to the note of", "Nothing to add to the note of")
        case .note(_, let text, false) where text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: ("Took the note off", "Had no note")
        case .note: ("Wrote the note of", "The note is that already")
        }
        var lines: [String] = []
        let changed = strings(answer["changed"]), unchanged = strings(answer["unchanged"])
        if !changed.isEmpty { lines.append("\(done): \(changed.joined(separator: ", ")).") }
        if !unchanged.isEmpty { lines.append("\(notDone): \(unchanged.joined(separator: ", ")).") }
        let failed = array(answer["failed"])
        if !failed.isEmpty {
            lines.append("Failed:")
            lines += failed.map { failure in
                "  " + [string(failure["family"]), string(failure["path"])].compactMap(\.self).joined(separator: "  ") + ": \(string(failure["reason"]) ?? "")"
            }
        }
        return lines.isEmpty ? "Nothing to change." : lines.joined(separator: "\n")
    }
}
