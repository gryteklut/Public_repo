@{
    Severity     = @('Warning', 'Error')
    ExcludeRules = @(
        'PSUseBOMForUnicodeEncodedFile',
        'PSUseSingularNouns',
        'PSAvoidUsingEmptyCatchBlock',
        'PSUseShouldProcessForStateChangingFunctions'
    )
}
