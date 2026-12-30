/** Utility: the business hours the Lead jobs work in, addresses and picklist look-ups. */
@IsTest
private class UtilityTest {

    // Four Lead jobs in QA stop working when this method is missing
    @IsTest
    static void businessHoursFollowTheOrgsDefault() {
        Id defaultHours = [SELECT Id FROM BusinessHours WHERE IsDefault = true LIMIT 1].Id;
        Assert.areEqual(BusinessHours.isWithin(defaultHours, System.now()), Utility.isWithinBusinessHours());
    }

    private static Utility.AddressRequest address(String state, String country) {
        Utility.AddressRequest request = new Utility.AddressRequest();
        request.street = ' 1 Main Street ';
        request.city = 'Colombo';
        request.stateCode = state;
        request.postalCode = '00100';
        request.countryCode = country;
        return request;
    }

    @IsTest
    static void anAddressReadsWithLabelsInsteadOfCodes() {
        Schema.PicklistEntry country = Project__c.Project_Location__CountryCode__s.getDescribe().getPicklistValues()[0];
        Schema.PicklistEntry state = Project__c.Project_Location__StateCode__s.getDescribe().getPicklistValues()[0];

        List<Utility.AddressResponse> answers = Utility.formatProjectAddress(new List<Utility.AddressRequest>{
            address('no such state', country.getValue()),
            address(state.getValue(), null),
            address(state.getValue(), 'no such country')
        });

        Assert.areEqual('1 Main Street, Colombo, no such state, 00100, ' + country.getLabel(), answers[0].formattedAddress);
        Assert.areEqual('1 Main Street, Colombo, ' + state.getLabel() + ', 00100', answers[1].formattedAddress);
        Assert.areEqual('1 Main Street, Colombo, ' + state.getValue() + ', 00100, no such country', answers[2].formattedAddress);
    }

    @IsTest
    static void aStateIsOnlyNamedForItsOwnCountry() {
        Schema.PicklistEntry state = Project__c.Project_Location__StateCode__s.getDescribe().getPicklistValues()[0];
        Integer named = 0;
        List<Schema.PicklistEntry> countries = Project__c.Project_Location__CountryCode__s.getDescribe().getPicklistValues();
        for (Schema.PicklistEntry country : countries) {
            if (named == 0 && Utility.getStateLabel(state.getValue(), country.getValue(),
                    Project__c.Project_Location__StateCode__s, Project__c.Project_Location__CountryCode__s) != null) {
                named++;
            }
        }
        Assert.areEqual(1, named, 'The state belongs to one of the countries.');
        Assert.isNull(Utility.getStateLabel(null, null, Project__c.Project_Location__StateCode__s,
            Project__c.Project_Location__CountryCode__s));
    }

    @IsTest
    static void picklistValuesAreFoundByLabelAndMistakesAreReported() {
        Utility.PicklistOption first = Utility.getPicklistValues('Lead', 'Status')[0];
        Assert.areEqual(first.value, Utility.getPicklistValueByLabel(Lead.Status, ' ' + first.label.toUpperCase() + ' '));

        Integer refused = 0;
        for (List<String> wrong : new List<List<String>>{
            new List<String>{ 'NoSuchObject__c', 'Status' }, new List<String>{ 'Lead', 'NoSuchField__c' }, new List<String>{ 'Lead', 'LastName' }
        }) {
            try {
                Utility.getPicklistValues(wrong[0], wrong[1]);
            } catch (AuraHandledException e) {
                refused++;
            }
        }
        Assert.areEqual(3, refused);
        try {
            Utility.getPicklistValueByLabel(Lead.Status, 'no such label');
            Assert.fail('An unknown label must be reported.');
        } catch (Utility.PicklistValueException e) {
            Assert.isTrue(e.getMessage().contains('no such label'));
        }
    }
}