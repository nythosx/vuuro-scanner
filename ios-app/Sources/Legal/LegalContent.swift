
import Foundation

struct LegalSection: Identifiable {
    let id = UUID()
    let heading: String
    let body: String
}

enum LegalDocument {
    static let currentVersion = "1.1"
    static let effectiveDate = "2026-12-18"

    static let termsOfService: [LegalSection] = [
        LegalSection(
            heading: "1. Acceptance of these Terms",
            body: "By starting a scan with Vuuro Scan, you agree to these Terms of Service and to the Privacy Policy below. If you do not agree, do not use the app to capture, upload, or export a scan. These Terms apply to whoever uses the app (the \"user\"), whether you scan your own home or scan for work, separately from any tenant or occupant whose consent is captured for a specific unit, which is addressed in Section 3."
        ),
        LegalSection(
            heading: "2. What this app does",
            body: "Vuuro Scan uses Apple RoomPlan and your device's LiDAR sensor to capture the geometry of a room or unit, and turns that capture into a floor plan with area, perimeter, and related measurements, plus any photos and notes you attach. These measurements are indicative and NEN2580-inspired. They are not a certified survey, and must not be relied on as one for legal, tax, valuation, or regulatory purposes without independent verification."
        ),
        LegalSection(
            heading: "3. Occupant consent",
            body: "If someone else lives in the home you scan, you confirm, before scanning, that you have their consent, in whatever form applicable local law and, if you scan for work, your organisation's policy require. If you scan your own home and live there yourself, this does not apply. Vuuro Scan records that you toggled this confirmation on; it does not itself obtain, verify, or store proof of the occupant's consent beyond that flag. Getting real, valid consent is your responsibility, not the app's."
        ),
        LegalSection(
            heading: "4. Your account for this scan",
            body: "Each scan is tied to the property you enter, the unit and organisation if you enter them, and an access token made for that scan. You're responsible for keeping that token, and any share code you generate for it, only with people you intend to give full access (view, export, and delete) to that scan."
        ),
        LegalSection(
            heading: "5. Acceptable use",
            body: "You agree to use the app only to scan homes and buildings you own, live in, or have the right to scan, for example to sell, rent out, or manage them, and not to scan a person without their knowledge where the law requires it."
        ),
        LegalSection(
            heading: "6. No warranty",
            body: "The app, and every floor plan, measurement, photo, or export it produces, is provided \"as is,\" without warranty of any kind, express or implied, including accuracy, fitness for a particular purpose, or non-infringement. RoomPlan and LiDAR capture have known real-world limits (reflective or transparent surfaces, unusual room shapes, low light) that can affect accuracy."
        ),
        LegalSection(
            heading: "7. Limitation of liability",
            body: "To the maximum extent permitted by law, the app's provider is not liable for any indirect, incidental, or consequential damages arising from your use of the app or reliance on its output, including decisions made based on an indicative measurement."
        ),
        LegalSection(
            heading: "8. Changes to these Terms",
            body: "These Terms may be updated as the app changes. The version and effective date at the top of this screen tell you which version you're looking at. Continuing to use the app after an update means you accept the revised Terms."
        ),
        LegalSection(
            heading: "9. Contact",
            body: "Questions about these Terms can go to Vuuro, or to the organisation that asked you to use the app."
        ),
    ]

    static let privacyPolicy: [LegalSection] = [
        LegalSection(
            heading: "1. What we collect",
            body: "When you use Vuuro Scan, the app collects: the property you enter, and the unit and organisation if you enter them; the room shapes the phone measures (walls, floors, openings, and where furniture stands); the photos the app takes while you scan and any photos and notes you add; the location of the phone at the time of a scan, only if you allow it (declining only skips the location, the scan still works); and technical data needed to run the scan, such as its access token and an activity log kept on your phone."
        ),
        LegalSection(
            heading: "2. How it's used",
            body: "This data is used to make the floor plan, the exports (image and PDF), the 3D model and the web tour of the home you scanned, to let the people you choose view them, and to keep a log of who viewed or exported a scan. It is not used for advertising."
        ),
        LegalSection(
            heading: "3. Where it's stored",
            body: "When you send a scan, it is stored on the Vuuro Scan Service the app is set up to use. If you scan for an organisation that runs its own Scan Service, it is stored there instead. Your phone also keeps its own list of your scans (History) and the captures on the phone until you delete them."
        ),
        LegalSection(
            heading: "4. Photos of your home",
            body: "The photos and 3D model show the inside of a home, so they can show personal belongings. Before you scan, put away anything you do not want in the photos. Anyone you give a scan's link or share code to can see these photos."
        ),
        LegalSection(
            heading: "5. Sharing",
            body: "A scan can only be opened with its access token or a link made for it. A share code gives full access to that scan (view, export, and delete), so only share it with someone you trust. A web tour link lets anyone who has it view the tour. We do not sell scan data."
        ),
        LegalSection(
            heading: "6. Retention and deletion",
            body: "You can remove a scan from History on your phone at any time (this does not delete it from the server), or ask in the app for it to be deleted from the server if you have access to that scan. It is then removed after 7 days, and the request can be cancelled until then. This removes its rooms, photos, notes, 3D model and web tour, and cannot be undone after that. If you scan for an organisation, its own retention policy also applies."
        ),
        LegalSection(
            heading: "7. Security",
            body: "We take reasonable technical and organizational measures to protect scans, including an access token per scan and an access log per scan. No way of sending or storing data is completely secure."
        ),
        LegalSection(
            heading: "8. Children's privacy",
            body: "This app is not directed at children and is not knowingly used to collect data from children."
        ),
        LegalSection(
            heading: "9. Your rights",
            body: "Depending on where you or the home are located, you may have rights to access, correct, or ask for deletion of data from a scan. You can delete a scan yourself in the app, or ask Vuuro, or the organisation you scanned for, to do it."
        ),
        LegalSection(
            heading: "10. Changes to this policy",
            body: "This policy may be updated as the app changes. The version and effective date at the top of this screen tell you which version you're looking at."
        ),
    ]
}
