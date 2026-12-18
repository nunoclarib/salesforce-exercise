trigger InstallmentTrigger on Installment__c(before insert, before update) {
    InstallmentTriggerHandler.syncDealer(Trigger.new, Trigger.oldMap);
}
