import { LightningElement, api } from 'lwc';
import { loadScript } from 'lightning/platformResourceLoader';
import sheetJs from '@salesforce/resourceUrl/SheetJS';
import importQuestions from '@salesforce/apex/QuestionnaireUploadController.importQuestions';

const HEADERS = [
    'Row Key',
    'Parent Row Key',
    'Room / Section',
    'Question Type',
    'Question Category',
    'Row Type',
    'Row Number',
    'Check Item',
    'Unit',
    'Quantity',
    'Unit Types',
    'Item Order',
    'Type Order',
    'Category Order',
    'Display Order',
    'Active'
];

const HEADER_KEYS = {
    'row key': 'rowKey',
    'parent row key': 'parentRowKey',
    'room / section': 'section',
    'question type': 'questionType',
    'question category': 'questionCategory',
    'row type': 'rowType',
    'row number': 'rowNumber',
    'check item': 'question',
    unit: 'unit',
    quantity: 'quantity',
    'unit types': 'unitTypes',
    'item order': 'itemOrder',
    'type order': 'typeOrder',
    'category order': 'categoryOrder',
    'display order': 'displayOrder',
    active: 'active'
};

const PREVIEW_LIMIT = 12;

export default class QuestionnaireUploader extends LightningElement {
    @api recordId;

    xlsx;
    isBusy = false;
    busyLabel = '';
    errorMessage = '';
    successMessage = '';
    importErrors = [];
    rows = [];

    connectedCallback() {
        loadScript(this, sheetJs)
            .then(() => {
                if (!window.XLSX) {
                    throw new Error('The Excel reader failed to initialize.');
                }
                this.xlsx = window.XLSX;
            })
            .catch((error) => {
                this.errorMessage = this.messageOf(error);
            });
    }

    get hasPreview() {
        return this.rows.length > 0;
    }

    get previewCount() {
        return this.rows.length;
    }

    get previewRows() {
        return this.rows.slice(0, PREVIEW_LIMIT);
    }

    get importButtonLabel() {
        return `Create ${this.rows.length} Questions`;
    }

    handleDownloadTemplate() {
        this.clearMessages();
        if (!this.xlsx) {
            this.errorMessage = 'The Excel library is still loading. Try again shortly.';
            return;
        }

        const workbook = this.xlsx.utils.book_new();
        const exampleRows = [
            HEADERS,
            [
                'DOOR-001',
                '',
                'LIVING ROOM',
                'Civil Items',
                'Main Door',
                'Question',
                'i.',
                'Timber door frame with architrave complete unit',
                'Nos',
                1,
                '3 BR',
                1,
                1,
                1,
                1,
                true
            ],
            [
                'DOOR-002',
                'DOOR-001',
                'LIVING ROOM',
                'Civil Items',
                'Main Door',
                'Sub Item',
                'a)',
                'SS hinges with 8 screws',
                'Nos',
                4,
                '3 BR',
                1,
                1,
                1,
                2,
                true
            ]
        ];
        const questionsSheet = this.xlsx.utils.aoa_to_sheet(exampleRows);
        questionsSheet['!cols'] = HEADERS.map((header) => ({
            wch: Math.max(header.length + 3, 18)
        }));
        this.xlsx.utils.book_append_sheet(workbook, questionsSheet, 'Questions');

        const instructions = [
            ['Checklist Question Import Template'],
            ['Upload this .xlsx file from the Project record page.'],
            ['Keep the header names unchanged. Each non-empty row creates one Questionnaire record.'],
            ['Row Key must be unique within this workbook. Parent Row Key is optional for Question rows.'],
            ['Use Row Type Question for a top-level checklist row and Sub Item for a nested row.'],
            ['A Sub Item must refer to an earlier Question/Sub Item Row Key in Parent Row Key.'],
            ['Repeat Room / Section, Question Type, Question Category and Unit Types for every question row.'],
            ['Question Type values: Civil Items or MEP Items. Unit values must match the Salesforce Unit picklist.'],
            ['Unit Types: use 1 BedRoom, 2 BedRoom, 3 BedRoom, 4 BedRoom or Studio; separate multiple values with semicolons.'],
            ['Quantity and order fields must be numeric. Active accepts TRUE/FALSE and defaults to TRUE when blank.'],
            ['The sample rows show a parent and a child. Replace or delete them before importing your real checklist.'],
            ['A workbook can contain up to 2,000 question rows. Imports are all-or-nothing.']
        ];
        const instructionsSheet = this.xlsx.utils.aoa_to_sheet(instructions);
        instructionsSheet['!cols'] = [{ wch: 112 }];
        this.xlsx.utils.book_append_sheet(workbook, instructionsSheet, 'Instructions');
        this.xlsx.writeFile(workbook, 'Checklist_Question_Template.xlsx');
    }

    async handleFileChange(event) {
        const file = event.target.files && event.target.files[0];
        event.target.value = null;
        if (!file) {
            return;
        }

        this.clearMessages();
        this.rows = [];
        if (!this.xlsx) {
            this.errorMessage = 'The Excel library is still loading. Try again shortly.';
            return;
        }
        if (!file.name.toLowerCase().endsWith('.xlsx')) {
            this.errorMessage = 'Upload an .xlsx workbook downloaded from the template button.';
            return;
        }

        this.isBusy = true;
        this.busyLabel = 'Reading workbook...';
        try {
            const bytes = await this.readFile(file);
            const workbook = this.xlsx.read(bytes, { type: 'array' });
            const worksheet = workbook.Sheets.Questions;
            if (!worksheet) {
                throw new Error('The workbook must contain a sheet named "Questions".');
            }

            this.rows = this.parseWorksheet(worksheet);
            if (!this.rows.length) {
                throw new Error('The Questions sheet does not contain any question rows.');
            }
        } catch (error) {
            this.rows = [];
            this.errorMessage = this.messageOf(error);
        } finally {
            this.isBusy = false;
            this.busyLabel = '';
        }
    }

    parseWorksheet(worksheet) {
        const matrix = this.xlsx.utils.sheet_to_json(worksheet, {
            header: 1,
            defval: '',
            raw: false,
            blankrows: true
        });
        if (matrix.length < 2) {
            throw new Error('The Questions sheet must include a header row and question rows.');
        }

        const headerRow = matrix[0].map((value) =>
            String(value || '').trim().toLowerCase()
        );
        const duplicateHeaders = Object.keys(HEADER_KEYS).filter(
            (header) => headerRow.filter((candidate) => candidate === header).length > 1
        );
        if (duplicateHeaders.length) {
            throw new Error(`Duplicate template headers: ${duplicateHeaders.join(', ')}.`);
        }
        const missingHeaders = Object.keys(HEADER_KEYS).filter(
            (header) => !headerRow.includes(header)
        );
        if (missingHeaders.length) {
            throw new Error(`Missing required template headers: ${missingHeaders.join(', ')}.`);
        }

        return matrix.slice(1).reduce((parsed, values, index) => {
            if (!values.some((value) => String(value || '').trim())) {
                return parsed;
            }
            const row = { sheetRow: index + 2 };
            headerRow.forEach((header, columnIndex) => {
                const key = HEADER_KEYS[header];
                if (key) {
                    row[key] = String(values[columnIndex] ?? '').trim();
                }
            });
            row.quantity = this.numberOrNull(row.quantity, row.sheetRow, 'Quantity');
            row.itemOrder = this.numberOrNull(row.itemOrder, row.sheetRow, 'Item Order');
            row.typeOrder = this.numberOrNull(row.typeOrder, row.sheetRow, 'Type Order');
            row.categoryOrder = this.numberOrNull(row.categoryOrder, row.sheetRow, 'Category Order');
            row.displayOrder = this.numberOrNull(row.displayOrder, row.sheetRow, 'Display Order');
            row.active = row.active === '' ? true : this.parseBoolean(row.active, row.sheetRow);
            parsed.push(row);
            return parsed;
        }, []);
    }

    async handleImport() {
        if (!this.recordId) {
            this.errorMessage = 'Open this uploader from a Project record.';
            return;
        }
        if (!this.rows.length) {
            this.errorMessage = 'Upload a valid Questions sheet before importing.';
            return;
        }

        this.clearMessages();
        this.isBusy = true;
        this.busyLabel = 'Validating and creating questionnaire records...';
        try {
            const result = await importQuestions({
                projectId: this.recordId,
                rowsJson: JSON.stringify(this.rows)
            });
            if (result.errors && result.errors.length) {
                this.importErrors = result.errors;
                return;
            }
            this.successMessage = `Created ${result.createdCount} questionnaire records.`;
            this.rows = [];
        } catch (error) {
            this.errorMessage = this.messageOf(error);
        } finally {
            this.isBusy = false;
            this.busyLabel = '';
        }
    }

    readFile(file) {
        return new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => resolve(reader.result);
            reader.onerror = () => reject(new Error('The selected workbook could not be read.'));
            reader.readAsArrayBuffer(file);
        });
    }

    numberOrNull(value, rowNumber, label) {
        if (!value) {
            return null;
        }
        const number = Number(value);
        if (!Number.isFinite(number)) {
            throw new Error(`Row ${rowNumber}: ${label} must be a number.`);
        }
        return number;
    }

    parseBoolean(value, rowNumber) {
        const normalized = value.toLowerCase();
        if (['true', 'yes', '1'].includes(normalized)) {
            return true;
        }
        if (['false', 'no', '0'].includes(normalized)) {
            return false;
        }
        throw new Error(`Row ${rowNumber}: Active must be TRUE or FALSE.`);
    }

    clearMessages() {
        this.errorMessage = '';
        this.successMessage = '';
        this.importErrors = [];
    }

    messageOf(error) {
        return error?.body?.message || error?.message || 'The workbook operation failed.';
    }
}