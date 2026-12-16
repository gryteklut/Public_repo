@{
    Severity     = @('Warning', 'Error')
    ExcludeRules = @(
        'PSUseBOMForUnicodeEncodedFile',
        'PSUseSingularNouns',
        'PSAvoidAssignmentToAutomaticVariable',
        'PSAvoidUsingEmptyCatchBlock',
        'PSUseShouldProcessForStateChangingFunctions',
        'PSReviewUnusedParameter',
        'PSUseDeclaredVarsMoreThanAssignments'
    )
}
