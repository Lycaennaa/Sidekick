import AppKit

@MainActor
enum AppLauncherCalculatorGuide {
    static func show() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Natural-language calculator"
        alert.informativeText = """
        Type a phrase in the launcher. Sidekick shows the answer and how it interpreted your query.

        MATH & PERCENTAGES
        18 * (3 + 2)
        15% of 80  ·  80 plus 15%  ·  80 less 15%
        15% tip on 80  ·  15% tax on 80  ·  20% off 80

        UNIT CONVERSIONS (OFFLINE)
        5 ft in cm  ·  2 kg to lb  ·  20 °C in °F
        1 L to cups  ·  60 mph in km/h  ·  1 GB in MB

        DATES & DURATIONS
        tomorrow  ·  in 3 weeks  ·  3 days ago
        days until 25 Dec  ·  90 minutes to hours  ·  9 am to 5 pm

        TIME ZONES
        time in Tokyo  ·  9 am London to New York

        Multiple matches show the best answer first, followed by other interpretations.
        Unsupported text stays in normal app search.

        Return copies the answer. Command-Return pastes it.
        Command-K opens reuse, unit swap, and history actions.
        Currency conversion is not available yet.

        """
        alert.addButton(withTitle: "Done")
        alert.runModal()
    }
}
