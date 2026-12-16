import Foundation

/// Shows a date with a Word date picture (`DateField.format`), as .NET `DatePicture`. The model's dates have no offset
/// of their own: like the other date writers of the port they are shown in UTC.
package enum DatePicture {
    /// The longest picture kept; a longer one is no date picture.
    package static let maxLength = 64

    /// The DATE field code, with the picture of the date when it has one.
    package static func instruction(_ date: DateField) -> String {
        guard let picture = date.format, !picture.isEmpty, picture.utf16.count <= maxLength, !picture.contains("\"") else {
            return "DATE"
        }
        return "DATE \\@ \"\(picture)\""
    }

    /// The date as the picture shows it (English names); without a picture `yyyy-MM-dd`.
    package static func format(_ value: Date, _ picture: String?) -> String {
        guard let picture, !picture.isEmpty, picture.utf16.count <= maxLength else {
            return render(value, tokens("yyyy-MM-dd", value))
        }
        return render(value, tokens(picture, value))
    }

    /// One piece of the shown date: a run of one date or time letter, or literal text.
    private enum Token {
        case field(Character, Int)
        case literal(String)
    }

    /// The pieces of a Word picture: the letters of the date and time parts are the same as .NET's (Word also takes y
    /// and d in capitals), AM/PM becomes the designator (am/pm the lower case text of the value), quoted text and
    /// every other character is literal. A run of one letter is one piece, as in a .NET custom format.
    private static func tokens(_ picture: String, _ value: Date) -> [Token] {
        let characters = Array(picture)
        var result: [Token] = []
        func add(_ letter: Character) {
            if case let .field(last, count)? = result.last, last == letter {
                result[result.count - 1] = .field(letter, count + 1)
            } else {
                result.append(.field(letter, 1))
            }
        }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "'" {
                // Quoted text: literal up to the closing quote.
                let end = characters[(index + 1)...].firstIndex(of: "'")
                result.append(.literal(String(characters[(index + 1)..<(end ?? characters.count)])))
                index = (end ?? characters.count) + 1
                continue
            }
            if index + 5 <= characters.count, String(characters[index..<(index + 5)]).uppercased() == "AM/PM" {
                if character == "a" {
                    result.append(.literal(hour(value) < 12 ? "am" : "pm"))
                } else {
                    add("t")
                    add("t")
                }
                index += 5
                continue
            }
            switch character {
            case "d", "D": add("d")
            case "y", "Y": add("y")
            case "M", "H", "h", "m", "s": add(character)
            default: result.append(.literal(String(character)))
            }
            index += 1
        }
        return result
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func hour(_ value: Date) -> Int { calendar.component(.hour, from: value) }

    private static let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                                 "October", "November", "December"]

    /// The pieces shown as .NET's invariant culture shows the custom format letters.
    private static func render(_ value: Date, _ tokens: [Token]) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: value)
        func padded(_ number: Int, _ width: Int) -> String {
            let text = String(number)
            return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
        }
        var result = ""
        for token in tokens {
            switch token {
            case let .literal(text):
                result += text
            case let .field(letter, count):
                switch letter {
                case "d":
                    let day = parts.day!, weekday = days[parts.weekday! - 1]
                    result += count == 1 ? String(day) : count == 2 ? padded(day, 2) : count == 3 ? String(weekday.prefix(3)) : weekday
                case "M":
                    let month = parts.month!, name = months[month - 1]
                    result += count == 1 ? String(month) : count == 2 ? padded(month, 2) : count == 3 ? String(name.prefix(3)) : name
                case "y":
                    let year = parts.year!
                    result += count == 1 ? String(year % 100) : count == 2 ? padded(year % 100, 2) : padded(year, count)
                case "h":
                    let twelve = parts.hour! % 12 == 0 ? 12 : parts.hour! % 12
                    result += count == 1 ? String(twelve) : padded(twelve, 2)
                case "H": result += count == 1 ? String(parts.hour!) : padded(parts.hour!, 2)
                case "m": result += count == 1 ? String(parts.minute!) : padded(parts.minute!, 2)
                case "s": result += count == 1 ? String(parts.second!) : padded(parts.second!, 2)
                default: // "t": the designator, one letter of it for a single t
                    let designator = parts.hour! < 12 ? "AM" : "PM"
                    result += count == 1 ? String(designator.prefix(1)) : designator
                }
            }
        }
        return result
    }
}
