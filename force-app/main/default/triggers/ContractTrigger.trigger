// The agent contracts of channel partners (PartnerContractService): Generate Contract (a contract saved on a partner
// account without a stage) and the CP Executive's stage changes. A new contract also gets its Documents (its own
// SharePoint folder inside the account folder; ContractDocumentService).
trigger ContractTrigger on Contract (before insert, after insert, before update, after update) {
    if (Trigger.isInsert && Trigger.isBefore) {
        PartnerContractService.beforeInsert(Trigger.new);
    } else if (Trigger.isInsert) {
        PartnerContractService.afterInsert(Trigger.new);
        ContractDocumentService.afterInsert(Trigger.new);
    } else if (Trigger.isBefore) {
        PartnerContractService.beforeUpdate(Trigger.new, Trigger.oldMap);
    } else {
        PartnerContractService.afterUpdate(Trigger.new, Trigger.oldMap);
    }
}