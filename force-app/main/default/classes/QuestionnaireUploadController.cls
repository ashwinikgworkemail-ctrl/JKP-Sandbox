public with sharing class QuestionnaireUploadController {

    private static final Integer MAX_IMPORT_ROWS = 2000;
    private static final Integer MAX_ERRORS = 25;

    public class ImportResult {
        @AuraEnabled public Integer createdCount;
        @AuraEnabled public List<String> errors;
    }

    private class ImportRow {
        public String rowKey;
        public String parentRowKey;
        public String section;
        public String questionType;
        public String questionCategory;
        public String rowType;
        public String rowNumber;
        public String question;
        public String unit;
        public Decimal quantity;
        public String unitTypes;
        public Decimal itemOrder;
        public Decimal typeOrder;
        public Decimal categoryOrder;
        public Decimal displayOrder;
        public Boolean active;
        public Integer sheetRow;
        public Integer rowIndex;
        public List<String> parseErrors = new List<String>();
    }

    @AuraEnabled
    public static ImportResult importQuestions(
        Id projectId,
        String rowsJson
    ) {
        if (projectId == null) {
            throw new AuraHandledException('A Project is required.');
        }

        List<Project__c> projects = [
            SELECT Id
            FROM Project__c
            WHERE Id = :projectId
            WITH USER_MODE
            LIMIT 1
        ];
        if (projects.isEmpty()) {
            throw new AuraHandledException('The selected Project could not be found.');
        }

        List<ImportRow> rows = parseRows(rowsJson);
        ImportResult result = new ImportResult();
        result.createdCount = 0;
        result.errors = validateRows(rows);

        if (!result.errors.isEmpty()) {
            return result;
        }

        Map<String, Id> recordIdByKey = new Map<String, Id>();
        List<QC_Checklist_Questionnaire__c> records = new List<QC_Checklist_Questionnaire__c>();

        for (ImportRow row : rows) {
            QC_Checklist_Questionnaire__c question = new QC_Checklist_Questionnaire__c(
                Project__c = projects[0].Id,
                Section__c = row.section.trim(),
                Question_Type__c = row.questionType.trim(),
                Question_Category__c = trimToNull(row.questionCategory),
                Row_Type__c = row.rowType.trim(),
                Row_Number__c = trimToNull(row.rowNumber),
                Question__c = row.question.trim(),
                Unit__c = trimToNull(row.unit),
                Quantity__c = row.quantity,
                Unit_Type__c = normalizeUnitTypes(row.unitTypes),
                Item_Order__c = row.itemOrder,
                Type_Order__c = row.typeOrder,
                Category_Order__c = row.categoryOrder,
                Display_Order__c = row.displayOrder,
                Is_Active__c = row.active == null ? true : row.active
            );
            records.add(question);
        }

        insert as user records;

        List<QC_Checklist_Questionnaire__c> childrenToUpdate =
            new List<QC_Checklist_Questionnaire__c>();

        for (Integer index = 0; index < rows.size(); index++) {
            ImportRow row = rows[index];
            recordIdByKey.put(row.rowKey.trim(), records[index].Id);

            if (String.isNotBlank(row.parentRowKey)) {
                childrenToUpdate.add(new QC_Checklist_Questionnaire__c(
                    Id = records[index].Id,
                    Parent_Question__c =
                        recordIdByKey.get(row.parentRowKey.trim())
                ));
            }
        }

        if (!childrenToUpdate.isEmpty()) {
            update as user childrenToUpdate;
        }

        result.createdCount = records.size();
        return result;
    }

    private static List<ImportRow> parseRows(String rowsJson) {
        if (String.isBlank(rowsJson)) {
            throw new AuraHandledException(
                'The uploaded workbook does not contain question rows.'
            );
        }

        List<Object> rawRows;
        try {
            rawRows = (List<Object>) JSON.deserializeUntyped(rowsJson);
        } catch (Exception exceptionValue) {
            throw new AuraHandledException(
                'The uploaded question data could not be read.'
            );
        }

        if (rawRows.isEmpty()) {
            throw new AuraHandledException(
                'The uploaded workbook does not contain question rows.'
            );
        }

        if (rawRows.size() > MAX_IMPORT_ROWS) {
            throw new AuraHandledException(
                'A workbook can contain at most ' +
                MAX_IMPORT_ROWS +
                ' question rows. Split larger checklists by unit type.'
            );
        }

        List<ImportRow> rows = new List<ImportRow>();
        Integer sheetRow = 1;

        for (Object rawRow : rawRows) {
            sheetRow++;
            Map<String, Object> values = (Map<String, Object>) rawRow;
            ImportRow row = new ImportRow();
            row.rowIndex = rows.size();
            row.sheetRow = integerValue(
                values.get('sheetRow'),
                sheetRow,
                row
            );
            row.rowKey = textValue(values.get('rowKey'));
            row.parentRowKey = textValue(values.get('parentRowKey'));
            row.section = textValue(values.get('section'));
            row.questionType = textValue(values.get('questionType'));
            row.questionCategory = textValue(values.get('questionCategory'));
            row.rowType = textValue(values.get('rowType'));
            row.rowNumber = textValue(values.get('rowNumber'));
            row.question = textValue(values.get('question'));
            row.unit = textValue(values.get('unit'));
            row.unitTypes = textValue(values.get('unitTypes'));
            row.itemOrder = decimalValue(values.get('itemOrder'), 'Item Order', row);
            row.typeOrder = decimalValue(values.get('typeOrder'), 'Type Order', row);
            row.categoryOrder = decimalValue(values.get('categoryOrder'), 'Category Order', row);
            row.displayOrder = decimalValue(values.get('displayOrder'), 'Display Order', row);
            row.quantity = decimalValue(values.get('quantity'), 'Quantity', row);
            row.active = booleanValue(values.get('active'), row);
            rows.add(row);
        }

        return rows;
    }

    private static List<String> validateRows(List<ImportRow> rows) {
        List<String> errors = new List<String>();
        Set<String> rowKeys = new Set<String>();
        Map<String, ImportRow> rowByKey = new Map<String, ImportRow>();
        Set<String> allowedQuestionTypes = picklistValues(
            QC_Checklist_Questionnaire__c.Question_Type__c
        );
        Set<String> allowedRowTypes = picklistValues(
            QC_Checklist_Questionnaire__c.Row_Type__c
        );
        Set<String> allowedUnits = picklistValues(
            QC_Checklist_Questionnaire__c.Unit__c
        );
        Set<String> allowedUnitTypes = picklistValues(
            QC_Checklist_Questionnaire__c.Unit_Type__c
        );

        for (ImportRow row : rows) {
            String key = row.rowKey == null ? '' : row.rowKey.trim();
            String rowPrefix = 'Row ' + row.sheetRow + ': ';

            for (String parseError : row.parseErrors) {
                addError(errors, rowPrefix + parseError);
            }

            if (String.isBlank(key)) {
                addError(errors, rowPrefix + 'Row Key is required.');
            } else if (rowKeys.contains(key)) {
                addError(errors, rowPrefix + 'Row Key "' + key + '" is duplicated.');
            } else {
                if (key.length() > 100) {
                    addError(errors, rowPrefix + 'Row Key cannot exceed 100 characters.');
                }
                rowKeys.add(key);
                rowByKey.put(key, row);
            }

            if (String.isBlank(row.section)) {
                addError(errors, rowPrefix + 'Room / Section is required.');
            } else if (row.section.length() > 255) {
                addError(errors, rowPrefix + 'Room / Section exceeds 255 characters.');
            }

            if (String.isBlank(row.question)) {
                addError(errors, rowPrefix + 'Check Item is required.');
            } else if (row.question.length() > 255) {
                addError(errors, rowPrefix + 'Check Item exceeds 255 characters.');
            }

            if (!allowedQuestionTypes.contains(row.questionType)) {
                addError(errors, rowPrefix + 'Question Type must be Civil Items or MEP Items.');
            }

            if (
                !allowedRowTypes.contains(row.rowType) ||
                (row.rowType != 'Question' && row.rowType != 'Sub Item')
            ) {
                addError(errors, rowPrefix + 'Row Type must be Question or Sub Item.');
            }

            if (!String.isBlank(row.unit) && !allowedUnits.contains(row.unit)) {
                addError(errors, rowPrefix + 'Unit "' + row.unit + '" is not a valid Unit picklist value.');
            }

            if (row.quantity != null && row.quantity < 0) {
                addError(errors, rowPrefix + 'Quantity cannot be negative.');
            }

            if (String.isBlank(row.unitTypes)) {
                addError(errors, rowPrefix + 'Unit Types is required.');
            } else {
                for (String unitType : normalizeUnitTypes(row.unitTypes).split(';')) {
                    if (!allowedUnitTypes.contains(unitType)) {
                        addError(
                            errors,
                            rowPrefix + 'Unit Type "' + unitType +
                            '" is not a valid Unit Type picklist value.'
                        );
                    }
                }
            }

            if (!String.isBlank(row.parentRowKey) &&
                !String.isBlank(key) &&
                row.parentRowKey.trim() == key) {
                addError(errors, rowPrefix + 'A row cannot be its own parent.');
            }

            if (row.rowType == 'Sub Item' &&
                String.isBlank(row.parentRowKey)) {
                addError(errors, rowPrefix + 'Sub Item requires a Parent Row Key.');
            }

            if (row.rowType == 'Question' &&
                !String.isBlank(row.parentRowKey)) {
                addError(errors, rowPrefix + 'Use Row Type "Sub Item" when a Parent Row Key is provided.');
            }

            if (errors.size() >= MAX_ERRORS) {
                break;
            }
        }

        if (errors.isEmpty()) {
            for (ImportRow row : rows) {
                if (String.isBlank(row.parentRowKey)) {
                    continue;
                }

                ImportRow parent = rowByKey.get(row.parentRowKey.trim());
                if (parent == null) {
                    addError(
                        errors,
                        'Row ' + row.sheetRow + ': Parent Row Key "' +
                        row.parentRowKey.trim() + '" was not found.'
                    );
                } else if (
                    parent.rowType != 'Question' &&
                    parent.rowType != 'Sub Item'
                ) {
                    addError(
                        errors,
                        'Row ' + row.sheetRow +
                        ': Parent Row Key must reference a Question or Sub Item.'
                    );
                } else if (parent.rowIndex >= row.rowIndex) {
                    addError(
                        errors,
                        'Row ' + row.sheetRow +
                        ': Parent Row Key must belong to a row above it.'
                    );
                }

                if (errors.size() >= MAX_ERRORS) {
                    break;
                }
            }
        }

        return errors;
    }

    private static Set<String> picklistValues(Schema.SObjectField fieldValue) {
        Set<String> values = new Set<String>();
        for (Schema.PicklistEntry entry : fieldValue.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                values.add(entry.getValue());
            }
        }
        return values;
    }

    private static String normalizeUnitTypes(String unitTypes) {
        List<String> normalized = new List<String>();
        for (String value : unitTypes.split('[;,]')) {
            String trimmedValue = value.trim();
            if (!String.isBlank(trimmedValue) && !normalized.contains(trimmedValue)) {
                normalized.add(trimmedValue);
            }
        }
        return String.join(normalized, ';');
    }

    private static String textValue(Object value) {
        return value == null ? null : String.valueOf(value).trim();
    }

    private static Decimal decimalValue(
        Object value,
        String label,
        ImportRow row
    ) {
        if (value == null || String.isBlank(String.valueOf(value))) {
            return null;
        }
        try {
            return Decimal.valueOf(String.valueOf(value));
        } catch (Exception exceptionValue) {
            row.parseErrors.add(label + ' must be numeric.');
            return null;
        }
    }

    private static Integer integerValue(
        Object value,
        Integer fallback,
        ImportRow row
    ) {
        if (value == null || String.isBlank(String.valueOf(value))) {
            return fallback;
        }
        try {
            Decimal parsedValue = Decimal.valueOf(String.valueOf(value));
            if (parsedValue != parsedValue.intValue()) {
                row.parseErrors.add('Sheet Row must be a whole number.');
                return fallback;
            }
            return parsedValue.intValue();
        } catch (Exception exceptionValue) {
            row.parseErrors.add('Sheet Row must be a whole number.');
            return fallback;
        }
    }

    private static Boolean booleanValue(Object value, ImportRow row) {
        if (value == null || String.isBlank(String.valueOf(value))) {
            return true;
        }
        String normalized = String.valueOf(value).trim().toLowerCase();
        if (normalized == 'true' || normalized == 'yes' || normalized == '1') {
            return true;
        }
        if (normalized == 'false' || normalized == 'no' || normalized == '0') {
            return false;
        }
        row.parseErrors.add('Active must be TRUE or FALSE.');
        return null;
    }

    private static String trimToNull(String value) {
        return String.isBlank(value) ? null : value.trim();
    }

    private static void addError(List<String> errors, String message) {
        if (errors.size() < MAX_ERRORS) {
            errors.add(message);
        }
    }
}