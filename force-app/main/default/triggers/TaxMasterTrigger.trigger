trigger TaxMasterTrigger on Tax_Master__c (after insert, after update) {
    // The rates of the bookings priced in the classification follow the Tax Master (BookingTaxRateService).
    BookingTaxRateService.afterTaxMasterSave(Trigger.new, Trigger.oldMap);
}