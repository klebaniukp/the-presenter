import CoreText
import CryptoKit
import Foundation
import PresenterLibrary

/// The arguments of `install`.
struct InstallOptions: Equatable {
    static let usage = "usage: presenter-fonts install [--accept-license] [--replace] [--archive FILE] [--force]"

    var isLicenseAccepted = false
    var replaces = false
    var forces = false
    var archive: String? // the last `--archive`

    init(parsing arguments: some Sequence<String>) throws(InstallError) {
        var rest = arguments.makeIterator()
        while let flag = rest.next() {
            switch flag {
            case "--accept-license": isLicenseAccepted = true
            case "--replace": replaces = true
            case "--force": forces = true
            case "--archive":
                guard let value = rest.next(), !value.hasPrefix("--"), !value.isEmpty else {
                    throw .arguments("--archive needs a value")
                }
                archive = value
            default:
                let name = (flag as NSString).lastPathComponent // without a folder
                throw .arguments("unknown argument \(LibraryTitle.cleaned(name))")
            }
        }
    }
}

/// Why `install` stopped before it was done. No message holds a path of this Mac.
enum InstallError: Error, Equatable {
    case root
    case arguments(String)
    case download(DownloadFailure)
    case archive(String) // the file cannot be had, whether given or downloaded
    case package(String) // it is not what it has to be
    case temporaryFolder
    case notAccepted
    case fontFolder
    case interrupted

    var exitCode: Int32 {
        switch self {
        case .root, .arguments, .download, .archive, .package, .temporaryFolder: ExitCode.unusable
        case .notAccepted: ExitCode.notAccepted
        case .fontFolder: ExitCode.incomplete
        case .interrupted: ExitCode.interrupted
        }
    }

    var message: String {
        let otherWay = "Download the package from \(AptosPackage.page) on this Mac and run "
            + "`presenter-fonts install --archive FILE`."
        return switch self {
        case .root: "do not run install as root: the fonts are installed for the user who runs it"
        case .arguments(let what): what
        case .download(let failure): "\(Self.describe(failure)). Nothing was installed. \(otherWay)"
        case .archive(let what): "\(what). Nothing was installed. \(otherWay)"
        case .package(let what): "the package is refused: \(what). Nothing was installed."
        case .temporaryFolder: "cannot write a temporary folder. Nothing was installed."
        case .notAccepted: "the licence was not accepted: nothing was installed "
            + "(answer in a terminal, or pass --accept-license)"
        case .fontFolder: "the user's font folder cannot be used: it must be a folder that can be written, not a link. "
            + "Nothing was installed."
        case .interrupted: "interrupted"
        }
    }

    private static func describe(_ failure: DownloadFailure) -> String {
        switch failure {
        case .offline: "cannot reach \(DownloadRules.host) (offline: connect and run again)"
        case .timedOut: "the download took too long"
        case .refusedAddress: "the download was sent to an address other than https://\(DownloadRules.host)"
        case .status(let status): "the server answered with status \(status)"
        case .tooLarge: "the download is larger than the package can be"
        case .notWritable: "the download cannot be written"
        case .failed(let code): "the download failed (error \(code))"
        }
    }
}

/// `presenter-fonts install`.
func runInstall(_ arguments: some Sequence<String> & Sendable, _ context: SetupContext) async -> Int32 {
    guard let machine = context.install else {
        context.print("error: install is not set up")
        return ExitCode.unusable
    }
    do {
        return try await Installer(context: context, machine: machine).run(arguments)
    } catch {
        // An interruption takes the temporary folder away, and what fails for that is not the reason.
        let reason = machine.interruption.isInterrupted ? .interrupted : error
        context.print("error: \(reason.message)")
        if case .arguments = reason { context.print(InstallOptions.usage) }
        return reason.exitCode
    }
}

/// What became of one font.
private enum Outcome: Equatable {
    case installed, replaced, alreadyInstalled
    case keptDiffers, keptFolder, notWritten
    case skipped(String) // the file that already provides it

    var isIncomplete: Bool { self == .keptDiffers || self == .keptFolder || self == .notWritten }

    func line(_ name: String) -> String {
        switch self {
        case .installed: "installed          \(name)"
        case .replaced: "replaced           \(name)"
        case .alreadyInstalled: "already installed  \(name)"
        case .keptDiffers: "kept, differs      \(name)  (--replace puts the package's in its place)"
        case .keptFolder: "kept               \(name)  (a folder has this name)"
        case .notWritten: "not written        \(name)"
        case .skipped(let other): "skipped            \(name)  (already provided by \(LibraryTitle.cleaned(other)))"
        }
    }
}

struct Installer {
    let context: SetupContext
    let machine: InstallContext

    func run(_ arguments: some Sequence<String>) async throws(InstallError) -> Int32 {
        let user = machine.userID()
        guard user.real != 0, user.effective != 0 else { throw .root }
        let options = try InstallOptions(parsing: arguments)

        if !options.forces, isAlreadyThere() {
            context.print("Aptos, Aptos Display and Aptos Narrow are already installed "
                + "(--force installs them again).")
            return ExitCode.success
        }

        let folder = machine.temporaryDirectory
            .appendingPathComponent("presenter-fonts-\(UUID().uuidString)", isDirectory: true)
        guard machine.interruption.makeFolder(folder) else { throw .temporaryFolder }
        defer { machine.interruption.removeFolder(folder) }

        let (archive, data) = try await fetch(options, into: folder)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        // Also of a package that is then refused, to tell which one it was.
        context.print("package: \(data.count) bytes, SHA-256 \(digest)")
        let contents = try AptosPackage.unpack(archive, into: folder, interruption: machine.interruption)
        for font in contents.fonts { context.print("  font     \(font.name)") }
        for name in contents.ignored { context.print("  ignored  \(name)") }

        showLicence(contents)
        if !options.isLicenseAccepted {
            context.print("Install these fonts for this user? Type yes:")
            let answer = machine.confirm()
            if machine.interruption.isInterrupted { throw .interrupted }
            guard answer == "yes" else { throw .notAccepted }
        }
        return try install(contents.fonts, replaces: options.replaces)
    }

    /// PowerPoint's own copy does not count: Keynote and The Presenter do not see it.
    private func isAlreadyThere() -> Bool {
        let catalogue = context.makeCatalogue()
        return AptosPackage.requiredNames.allSatisfy {
            !catalogue.sources(of: $0).isDisjoint(with: [.user, .computer])
        }
    }

    /// The archive in `folder` and its content, from the file that was named or from Microsoft.
    private func fetch(_ options: InstallOptions, into folder: URL) async throws(InstallError) -> (URL, Data) {
        let copy = folder.appendingPathComponent("package.zip", isDirectory: false)
        if let path = options.archive {
            // The person may name a link to the file.
            let data: Data
            switch readFile(URL(fileURLWithPath: path).resolvingSymlinksInPath(), limit: AptosPackage.maximumBytes) {
            case .data(let read): data = read
            case .tooLarge: throw .archive("the file is larger than the package can be")
            case .unreadable:
                let name = LibraryTitle.cleaned((path as NSString).lastPathComponent)
                throw .archive("cannot read \(name)")
            }
            guard let isWritten = machine.interruption.holding({ (try? data.write(to: copy)) != nil }) else {
                throw .interrupted
            }
            guard isWritten else { throw .temporaryFolder }
            return (copy, data)
        }

        guard let url = URL(string: AptosPackage.address), DownloadRules.allows(url) else {
            throw .download(.refusedAddress)
        }
        context.print("Downloading Microsoft's Aptos fonts from \(DownloadRules.host) ...")
        let answer: Downloaded
        do {
            answer = try await machine.downloader.download(url, to: copy)
        } catch {
            throw .download(error)
        }
        guard DownloadRules.allows(answer.url) else { throw .download(.refusedAddress) }
        guard answer.status == 200 else { throw .download(.status(answer.status)) }
        switch readFile(copy, limit: AptosPackage.maximumBytes) {
        case .data(let data):
            guard data.count >= machine.minimumArchiveBytes else {
                throw .archive("the download is smaller than the package can be")
            }
            return (copy, data)
        case .tooLarge: throw .download(.tooLarge)
        case .unreadable: throw .archive("the download cannot be read")
        }
    }

    /// The licence files of the package and the licence that the fonts carry, each line cleaned and set in.
    private func showLicence(_ contents: AptosPackage.Contents) {
        func show(_ text: String) {
            for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                context.print("  | " + LibraryTitle.visible(line.replacingOccurrences(of: "\t", with: "    ")))
            }
        }
        if contents.documents.isEmpty { context.print("The package has no licence file.") }
        for document in contents.documents {
            if let text = document.text {
                context.print("Licence file \(document.name):")
                show(text)
            } else {
                context.print("Licence file \(document.name) is not shown: read it from the archive.")
            }
        }
        var seen: Set<String> = []
        let licences = contents.fonts.flatMap(\.licences).filter { seen.insert($0).inserted }
        if licences.isEmpty { context.print("The fonts carry no licence text.") }
        for licence in licences {
            context.print("Licence as written in the font files:")
            show(String(licence.prefix(AptosPackage.textBytes)))
        }
    }

    func install(_ fonts: [AptosPackage.Font], replaces: Bool) throws(InstallError) -> Int32 {
        let folder = try openFontFolder()
        defer { close(folder) }
        var providers = postScriptNames(in: [machine.userFontsDirectory, machine.computerFontsDirectory])
        var isIncomplete = false
        for font in fonts {
            let read = readFile(font.file, limit: AptosPackage.fontBytes)
            let other = font.postScriptNames.lazy.compactMap { providers[FontCatalogue.key($0)] }.first
            // The whole of one file, so that an interruption never sees a part of it.
            guard let outcome = machine.interruption.holding({
                guard case .data(let data) = read else { return Outcome.notWritten }
                return place(data, as: font.name, in: folder, providedBy: other, replaces: replaces)
            }) else { throw .interrupted }
            if outcome == .installed || outcome == .replaced {
                for name in font.postScriptNames { providers[FontCatalogue.key(name)] = font.name }
            }
            isIncomplete = isIncomplete || outcome.isIncomplete
            context.print(outcome.line(font.name))
        }
        context.print("Fonts folder: this user's, ~/Library/Fonts")
        context.print("Quit and reopen PowerPoint, Keynote and The Presenter, or restart the Mac; "
            + "then run `presenter-fonts check`.")
        return isIncomplete ? ExitCode.incomplete : ExitCode.success
    }

    /// The user's font folder, made if it is not there. A link in its place is not followed.
    private func openFontFolder() throws(InstallError) -> Int32 {
        let folder = machine.userFontsDirectory
        // What goes wrong here shows when the folder is opened.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // `path` has no "/" at the end, which would make the system follow a link.
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw .fontFolder }
        return descriptor
    }

    /// Which file in `folders` provides each PostScript name, so that no font is installed twice.
    private func postScriptNames(in folders: [URL]) -> [String: String] {
        var found: [String: String] = [:]
        for folder in folders {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)
            while let file = files?.nextObject() as? URL {
                guard AptosPackage.fontExtensions.contains(file.pathExtension.lowercased()),
                      (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?
                          .isRegularFile == true else { continue }
                let faces = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? []
                for face in faces {
                    guard let name = CTFontDescriptorCopyAttribute(face, kCTFontNameAttribute) as? String else {
                        continue
                    }
                    found[FontCatalogue.key(name)] = file.lastPathComponent
                }
            }
        }
        return found
    }

    /// Whether `name` is one file directly in a folder, and not a hidden one ("." and ".." begin with a "." too).
    /// By bytes, as the file system reads it: a NUL would cut the name short.
    private static func isPlainName(_ name: String) -> Bool {
        let bytes = name.utf8
        return !bytes.isEmpty && bytes.first != UInt8(ascii: ".") && !bytes.contains(UInt8(ascii: "/"))
            && !bytes.contains(0)
    }

    /// Puts one font into the folder that is open as `folder`. All names count from it, and none is followed. Only a
    /// plain name is taken, whatever unpacking gave: with a "/" the calls below would leave the folder.
    private func place(_ data: Data, as name: String, in folder: Int32, providedBy other: String?,
                       replaces: Bool) -> Outcome {
        guard Self.isPlainName(name) else { return .notWritten }
        var info = stat()
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            let kind = info.st_mode & S_IFMT
            if kind == S_IFDIR { return .keptFolder }
            if kind == S_IFREG, info.st_size == data.count, isSame(data, as: name, in: folder) {
                return .alreadyInstalled
            }
            guard replaces else { return .keptDiffers }
            return write(data, as: name, in: folder, replaces: true) == 0 ? .replaced : .notWritten
        }
        guard errno == ENOENT else { return .notWritten }
        if let other { return .skipped(other) }
        switch write(data, as: name, in: folder, replaces: false) {
        case 0: return .installed
        case EEXIST: // made by someone else in the meantime
            return isSame(data, as: name, in: folder) ? .alreadyInstalled : .keptDiffers
        default: return .notWritten
        }
    }

    private func isSame(_ data: Data, as name: String, in folder: Int32) -> Bool {
        let descriptor = openat(folder, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0, case .data(let found) = readFile(descriptor, limit: data.count) else { return false }
        return found == data
    }

    /// Writes beside the target, syncs and renames, so that the name never stands for a part of a font. Without
    /// `replaces` an existing file stays. 0, or the `errno` of what failed; nothing is left behind then.
    private func write(_ data: Data, as name: String, in folder: Int32, replaces: Bool) -> Int32 {
        let staging = ".presenter-fonts-\(UUID().uuidString).partial"
        let output = openat(folder, staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { return errno }
        var failure: Int32 = 0
        if !writeAll(data, to: output) || fchmod(output, 0o644) != 0 || fsync(output) != 0 { failure = errno }
        if close(output) != 0, failure == 0 { failure = errno }
        if failure == 0 {
            let renamed = replaces ? renameat(folder, staging, folder, name)
                : renameatx_np(folder, staging, folder, name, UInt32(RENAME_EXCL))
            if renamed != 0 { failure = errno }
        }
        if failure != 0 {
            unlinkat(folder, staging, 0)
        } else {
            fsync(folder) // the font is there; a failure here only makes the rename less sure after a power cut
        }
        return failure
    }
}
