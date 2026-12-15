@{
    Severity     = @('Warning', 'Error')
    ExcludeRules = @(
        'PSUseBOMForUnicodeEncodedFile',
        'PSUseSingularNouns',
        'PSAvoidAssignmentToAutomaticVariable',
        # Best-effort uninstall/notify and SYSTEM scripts intentionally swallow non-fatal errors
        # and do not use ShouldProcess prompts.
        'PSAvoidUsingEmptyCatchBlock',
        'PSUseShouldProcessForStateChangingFunctions',
        # Dot-sourced test helpers and Windows harness progress output.
        'PSAvoidUsingWriteHost',
        'PSUseApprovedVerbs',
        'PSReviewUnusedParameter',
        'PSUseDeclaredVarsMoreThanAssignments'
    )
}
