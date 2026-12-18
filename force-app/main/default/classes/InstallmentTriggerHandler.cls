/**
 * Keeps Installment__c.Dealer__c (a denormalised copy of Contract__r.Dealer__c)
 * in sync. The dealer lookup lets the dealerPortfolio component filter
 * installments with an indexed, selective "Dealer__c = :id" predicate instead
 * of a cross-object join through the contract, which matters at 100k+ rows.
 */
public inherited sharing class InstallmentTriggerHandler {
    public static void syncDealer(List<Installment__c> records, Map<Id, Installment__c> oldMap) {
        Set<Id> contractIds = new Set<Id>();
        for (Installment__c i : records) {
            if (i.Contract__c != null) {
                contractIds.add(i.Contract__c);
            }
        }
        if (contractIds.isEmpty()) {
            return;
        }
        Map<Id, Financing_Contract__c> contracts = new Map<Id, Financing_Contract__c>(
            [SELECT Id, Dealer__c FROM Financing_Contract__c WHERE Id IN :contractIds]
        );
        for (Installment__c i : records) {
            Financing_Contract__c c = contracts.get(i.Contract__c);
            if (c != null && i.Dealer__c != c.Dealer__c) {
                i.Dealer__c = c.Dealer__c;
            }
        }
    }
}
