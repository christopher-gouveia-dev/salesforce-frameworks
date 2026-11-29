/**
 * @Description : Result of IProcessingHandler.checkEligibility: launch, classify as Impossible, or block the DML
 * @Version : 2.0.0
 */
public with sharing class ProcessingEligibility {
    public Boolean isEligible;
    public Boolean blockUi;
    public String message;

    private ProcessingEligibility(Boolean isEligible, Boolean blockUi, String message) {
        this.isEligible = isEligible;
        this.blockUi = blockUi;
        this.message = message;
    }

    public static ProcessingEligibility classifyOk() {
        return new ProcessingEligibility(true, false, null);
    }

    public static ProcessingEligibility classifyImpossible(String message) {
        return new ProcessingEligibility(false, false, message);
    }

    public static ProcessingEligibility block(String message) {
        return new ProcessingEligibility(false, true, message);
    }
}
