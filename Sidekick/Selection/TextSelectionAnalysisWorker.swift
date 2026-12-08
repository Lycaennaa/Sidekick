actor TextSelectionAnalysisWorker {
    func analyze(_ text: String) throws -> TextSelectionPresentationAnalysis {
        let cancellationCheck = { try Task.checkCancellation() }
        let metrics = try TextSelectionMetricsCalculator.measure(
            text,
            cancellationCheck: cancellationCheck
        )
        let localFileURL = try TextSelectionActionPerformer.localFileURL(
            for: text,
            cancellationCheck: cancellationCheck
        )
        try Task.checkCancellation()
        return TextSelectionPresentationAnalysis(metrics: metrics, localFileURL: localFileURL)
    }
}