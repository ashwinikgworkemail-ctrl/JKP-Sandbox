@RestResource(urlMapping='/api/v1/my-accounts-details')
global without sharing class API_MyAccountsDetails {

    // Only these charges are shown in my payables, in this order
    private static final List<String> PAYABLE_TYPES     = new List<String>{ 'UTILITY', 'ACT', 'INSURANCE', 'FB' };
    // Document types: DR/XR are invoices, DZ/DA are payments
    private static final List<String> INVOICE_DOC_TYPES = new List<String>{ 'DR', 'XR' };
    private static final List<String> PAID_DOC_TYPES    = new List<String>{ 'DZ', 'DA' };

    @HttpGet
    global static void getMyAccounts() {
        RestRequest request   = RestContext.request;
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            Map<String, String> requestParams = request != null && request.params != null ? request.params : new Map<String, String>();
            String rawUnitId = requestParams.get('unitId');

            MyAccountsResponse result = String.isBlank(rawUnitId) ? createResponse(false, 400, 'unitId is required', null) : getUnitAccountDetails(UserInfo.getUserId(), rawUnitId);

            response.statusCode   = result.statusCode;
            response.responseBody = Blob.valueOf(serializeResponse(result));
        } catch (Exception e) {
            System.debug('Error in API_MyAccountsDetails.getMyAccounts ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_MyAccountsDetails', 'getMyAccounts', e, null, 'SFA - SFDC');
            response.statusCode   = 500;
            response.responseBody = Blob.valueOf(serializeResponse(createResponse(false, 500, 'Failed to retrieve account details', null)));
        }
    }

    private static String serializeResponse(MyAccountsResponse result) {
        return JSON.serialize(result).replace('"currencyCode":', '"currency":');
    }

    private static MyAccountsResponse getUnitAccountDetails(String userId, String rawUnitId) {
        try {
            if (String.isBlank(userId)) {
                return createResponse(false, 400, 'Unable to identify the authenticated user', null);
            }
            String unitId = rawUnitId.trim();
            if (!isValidSalesforceId(unitId)) {
                return createResponse(false, 400, 'unitId is invalid', null);
            }

            Id accountId = getCustomerAccountId(userId);
            if (accountId == null) {
                return unitNotAccessible(unitId);
            }

            List<Opportunity> ownedOpportunities = [
                SELECT Id, Total_Amount_Including_Tax__c,CurrencyIsoCode, Total_Value_Billed__c,Total_Customization_Cost__c, Total_Amount_Paid__c,Total_Amount_Due__c, Total_Interest_Accumulated__c, Total_Payable__c,Unit__r.Floor__r.Block__r.Project__r.Name
                FROM Opportunity WHERE AccountId = :accountId AND Unit__c = :unitId WITH SYSTEM_MODE
                ORDER BY CreatedDate ASC LIMIT 1
            ];
            if (ownedOpportunities.isEmpty()) {
                return unitNotAccessible(unitId);
            }
            Opportunity opportunity = ownedOpportunities[0];

            UnitAccountData data = new UnitAccountData();
            data.UnitId            = unitId;
            data.propertyName      = getProjectName(opportunity.Unit__r);
            data.currencyCode      = opportunity.CurrencyIsoCode;
            data.accountSummaryUrl = buildAccountSummaryPdf(opportunity.Id);
            data.myAccount         = buildMyAccount(opportunity);
            data.myPayables        = buildMyPayables(accountId,opportunity.Id, opportunity.CurrencyIsoCode);

            return createResponse(true, 200, 'Account details retrieved successfully', data);
        } catch (Exception e) {
            System.debug('Error in API_MyAccountsDetails.getUnitAccountDetails ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_MyAccountsDetails', 'getUnitAccountDetails', e, null, 'SFA - SFDC');
            return createResponse(false, 500, 'Failed to retrieve account details', null);
        }
    }

    // Renders the AccountSummaryPdf Visualforce page as the logged in user and returns the PDF as base64.
    // A failure here must not break the rest of the account details, so it is logged and the value is left null.
    private static String buildAccountSummaryPdf(Id opportunityId) {
        try {
            PageReference summaryPage = Page.AccountSummaryPdf;
            summaryPage.getParameters().put('opportunityId', String.valueOf(opportunityId));
            Blob pdfBody = Test.isRunningTest() ? Blob.valueOf('Test PDF') : summaryPage.getContentAsPDF();
            return EncodingUtil.base64Encode(pdfBody);
        } catch (Exception e) {
            System.debug('Error in API_MyAccountsDetails.buildAccountSummaryPdf ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_MyAccountsDetails', 'buildAccountSummaryPdf', e, null, 'SFA - SFDC');
            return null;
        }
    }

    private static MyAccountWrapper buildMyAccount(Opportunity opportunity) {
        MyAccountWrapper myAccount = new MyAccountWrapper();
        String currencyCode = opportunity.CurrencyIsoCode;

        myAccount.purchasePrice = buildFigure('Purchased Price(Incl Tax)', opportunity.Total_Amount_Including_Tax__c,currencyCode );

        myAccount.figures = new List<FigureWrapper>();
        myAccount.figures.add(buildFigure('total_value_billed', 'Total Value Billed', opportunity.Total_Value_Billed__c,currencyCode));
        myAccount.figures.add(buildFigure('total_amount_paid', 'Total Amount Paid', opportunity.Total_Amount_Paid__c,currencyCode));
        myAccount.figures.add(buildFigure('total_amount_due', 'Total Amount Due', opportunity.Total_Amount_Due__c,currencyCode));
        myAccount.figures.add(buildPercentageFigure(opportunity.Total_Amount_Paid__c, opportunity.Total_Value_Billed__c));
        myAccount.figures.add(buildFigure('customization_amount', 'Customization Amount', opportunity.Total_Customization_Cost__c ,currencyCode));
        myAccount.figures.add(buildFigure('total_interest_accumulated', 'Total Interest Accumulated', opportunity.Total_Interest_Accumulated__c,currencyCode));

        myAccount.totalPayable      = buildFigure('Total Payable', opportunity.Total_Payable__c,currencyCode);
        myAccount.totalPayable.note = 'Includes due amount, applicable interest, and customization charges.';

        return myAccount;
    }

    // Utility, ACT, insurance and FB charges of the opportunity (in that order).
    // Invoiced = receipts of document type DR/XR, paid = DZ/DA, due = invoiced - paid.
    // The amounts are sums; each date is the latest Document_Date__c of that group (due is dated today).
    private static List<PayableWrapper> buildMyPayables(Id accountId, Id opportunityId, String fallbackCurrencyCode) {
        List<String> documentTypes = new List<String>();
        documentTypes.addAll(INVOICE_DOC_TYPES);
        documentTypes.addAll(PAID_DOC_TYPES);

        Map<String, PayableTotals> totalsByType = new Map<String, PayableTotals>();

        for (SAP_Receipt__c receipt : [
            SELECT Id, Amount__c, Transaction_Type__c, Document_Type__c, Document_Date__c, CurrencyIsoCode
            FROM SAP_Receipt__c
            WHERE Customer__c = :accountId AND Reversed__c = false AND Opportunity__c = :opportunityId
              AND Transaction_Type__c IN :PAYABLE_TYPES AND Document_Type__c IN :documentTypes
            WITH SYSTEM_MODE
        ]) {
            String typeKey      = receipt.Transaction_Type__c.trim().toUpperCase();
            String documentType = receipt.Document_Type__c.trim().toUpperCase();

            PayableTotals totals = totalsByType.get(typeKey);
            if (totals == null) {
                totals = new PayableTotals();
                totals.label        = receipt.Transaction_Type__c.trim();
                totals.currencyCode = String.isNotBlank(receipt.CurrencyIsoCode) ? receipt.CurrencyIsoCode : fallbackCurrencyCode;
                totalsByType.put(typeKey, totals);
            }

            Decimal amount      = receipt.Amount__c == null ? 0 : receipt.Amount__c;
            Date documentDate   = toDate(receipt.get('Document_Date__c'));

            if (INVOICE_DOC_TYPES.contains(documentType)) {
                totals.invoiced += amount;
                if (documentDate != null && (totals.invoicedDate == null || documentDate > totals.invoicedDate)) {
                    totals.invoicedDate = documentDate;
                }
            } else if (PAID_DOC_TYPES.contains(documentType)) {
                totals.paid += amount;
                if (documentDate != null && (totals.paidDate == null || documentDate > totals.paidDate)) {
                    totals.paidDate = documentDate;
                }
            }
        }

        List<PayableWrapper> payables = new List<PayableWrapper>();
        for (String typeKey : PAYABLE_TYPES) {
            PayableTotals totals = totalsByType.get(typeKey);
            if (totals == null) {
                continue;
            }
            Decimal due = totals.invoiced - totals.paid;

            PayableWrapper payable = new PayableWrapper();
            payable.chargeId  = typeKey.toLowerCase();
            payable.label     = totals.label;
            payable.amount    = due;
            payable.formatted = formatAmount(due, totals.currencyCode);

            payable.breakdown = new BreakdownWrapper();
            payable.breakdown.totalInvoiced = buildBreakdownEntry(totals.invoiced, totals.currencyCode, totals.invoicedDate);
            payable.breakdown.totalPaid     = buildBreakdownEntry(totals.paid, totals.currencyCode, totals.paidDate);
            payable.breakdown.totalDue      = buildBreakdownEntry(due, totals.currencyCode, Date.today());
            payables.add(payable);
        }
        return payables;
    }

    private static BreakdownEntry buildBreakdownEntry(Decimal amount, String currencyCode, Date entryDate) {
        BreakdownEntry entry = new BreakdownEntry();
        entry.amount        = amount;
        entry.formatted     = formatAmount(amount, currencyCode);
        entry.dateValue          = entryDate == null ? null : String.valueOf(entryDate);
        entry.formattedDate = entryDate == null ? null : formatDate(entryDate);
        return entry;
    }

    // dd/MM/yyyy
    private static String formatDate(Date value) {
        return String.valueOf(value.day()).leftPad(2, '0') + '/' + String.valueOf(value.month()).leftPad(2, '0') + '/' + value.year();
    }

    // Works whether the field is a Date or a Date/Time
    private static Date toDate(Object rawValue) {
        if (rawValue == null) {
            return null;
        }
        if (rawValue instanceof Datetime) {
            return ((Datetime) rawValue).date();
        }
        return (Date) rawValue;
    }

    private static FigureWrapper buildPercentageFigure(Decimal amountPaid, Decimal valueBilled) {
        Decimal percentage = 0;
        if (valueBilled != null && valueBilled != 0 && amountPaid != null) {
            percentage = (amountPaid / valueBilled) * 100;
        }
        Decimal roundedPercentage = percentage.setScale(2, System.RoundingMode.HALF_UP);

        FigureWrapper figure = new FigureWrapper();
        figure.key       = 'percentage_paid';
        figure.label     = 'Percentage Paid';
        figure.amount    = roundedPercentage;
        figure.formatted = roundedPercentage + ' %';
        return figure;
    }

    private static FigureWrapper buildFigure(String key, String label, Decimal amount, String currencyCode) {
        FigureWrapper figure = new FigureWrapper();
        figure.key       = key;
        figure.label     = label;
        figure.amount    = amount;
        figure.formatted = formatAmount(amount, currencyCode);
        return figure;
    }

    private static FigureWrapper buildFigure(String label, Decimal amount, String currencyCode) {
        FigureWrapper figure = new FigureWrapper();
        figure.label     = label;
        figure.amount    = amount;
        figure.formatted = formatAmount(amount, currencyCode);
        return figure;
    }

    // Currency prefix comes from the record's CurrencyIsoCode, nothing is hardcoded
    private static String formatAmount(Decimal amount, String currencyCode) {
        Decimal safeAmount = amount == null ? 0 : amount;
        Long wholeAmount = safeAmount.setScale(0, System.RoundingMode.HALF_UP).longValue();
        Boolean isNegative = wholeAmount < 0;
        String digits = String.valueOf(Math.abs(wholeAmount));

        String grouped = '';
        Integer count = 0;
        for (Integer i = digits.length() - 1; i >= 0; i--) {
            grouped = digits.substring(i, i + 1) + grouped;
            count++;
            if (count != digits.length() && Math.mod(count, 3) == 0) {
                grouped = ',' + grouped;
            }
        }
        String prefix = String.isNotBlank(currencyCode) ? currencyCode + ' ' : '';
        return prefix + (isNegative ? '-' : '') + grouped;
    }

    private static String getProjectName(Unit__c unit) {
        if (unit == null || unit.Floor__r == null || unit.Floor__r.Block__r == null || unit.Floor__r.Block__r.Project__r == null) {
            return null;
        }
        return unit.Floor__r.Block__r.Project__r.Name;
    }

    private static MyAccountsResponse unitNotAccessible(String unitId) {
        Boolean unitExists = ![SELECT Id FROM Unit__c WHERE Id = :unitId OR Unit_Name_Code__c =: unitId LIMIT 1].isEmpty();
        return unitExists ? createResponse(false, 403, 'You do not have access to this property/unit', null) : createResponse(false, 404, 'Unit not found', null);
    }

    private static Id getCustomerAccountId(String userId) {
        List<User> matchedUsers = [SELECT Id, ContactId, Contact.AccountId FROM User WHERE Id = :userId WITH SYSTEM_MODE LIMIT 1];
        return (!matchedUsers.isEmpty() && matchedUsers[0].Contact != null) ? matchedUsers[0].Contact.AccountId : null;
    }

    private static Boolean isValidSalesforceId(String recordId) {
        try {
            Id.valueOf(recordId);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static MyAccountsResponse createResponse(Boolean isSuccess, Integer httpStatusCode, String message, Object data) {
        MyAccountsResponse apiResponse = new MyAccountsResponse();
        apiResponse.success    = isSuccess;
        apiResponse.statusCode = httpStatusCode;
        apiResponse.message    = message;
        apiResponse.data       = data;
        return apiResponse;
    }

    private class PayableTotals {
        String label;
        String currencyCode;
        Decimal invoiced = 0;
        Decimal paid = 0;
        Date invoicedDate;
        Date paidDate;
    }

    public class MyAccountsResponse {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public Object data;
    }

    public class UnitAccountData {
        public String UnitId;
        public String propertyName;
        public String currencyCode;
        public String accountSummaryUrl;
        public MyAccountWrapper myAccount;
        public List<PayableWrapper> myPayables;
    }

    public class MyAccountWrapper {
        public FigureWrapper purchasePrice;
        public List<FigureWrapper> figures;
        public FigureWrapper totalPayable;
    }

    public class FigureWrapper {
        public String key;
        public String label;
        public Object amount;
        public String formatted;
        public String note;
    }

    public class PayableWrapper {
        public String chargeId;
        public String label;
        public Decimal amount;
        public String formatted;
        public BreakdownWrapper breakdown;
    }

    public class BreakdownWrapper {
        public BreakdownEntry totalInvoiced;
        public BreakdownEntry totalPaid;
        public BreakdownEntry totalDue;
    }

    public class BreakdownEntry {
        public Decimal amount;
        public String formatted;
        public String dateValue;
        public String formattedDate;
    }
}