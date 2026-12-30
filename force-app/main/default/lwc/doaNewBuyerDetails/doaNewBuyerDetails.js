import { LightningElement, api, track, wire } from 'lwc';
import { getObjectInfo, getPicklistValues } from 'lightning/uiObjectInfoApi';
import RECEIPT_OBJECT from '@salesforce/schema/Receipt_Log__c';
import MODE_FIELD from '@salesforce/schema/Receipt_Log__c.Mode_of_Payment__c';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh'; // 🚀 Eliminates manual browser refresh!
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import getWizardData from '@salesforce/apex/DOANewBuyerController.getWizardData';
import getDocumentStatus from '@salesforce/apex/DOANewBuyerController.getDocumentStatus';
import saveBuyerDetailsAndCloseTask from '@salesforce/apex/DOANewBuyerController.saveBuyerDetailsAndCloseTask';
import getStateOptions from '@salesforce/apex/DOANewBuyerController.getStateOptions';
import saveDeclaration from '@salesforce/apex/DOANewBuyerController.saveDeclaration';

// The first Deed of Assignment task, as one wizard: the documents, then the new buyer, then - on a
// Before DOA case only - the receipt the settlement was paid on. The last step is skipped entirely
// when the money is due on the day of the deed, because there is no receipt to record yet.
const STEP_DOCUMENTS = 1;
const STEP_BUYER     = 2;
const STEP_RECEIPT   = 3;

// The ticks that decide which documents step 1 asks for - each one is the Condition Field of a
// Document Category on that buyer type's checklist, and names the document it adds.
const INDIVIDUAL_DECLARATIONS = [
    { field: 'Is_Dual_Citizen__c',       label: 'Is Dual Citizen?',                    adds: 'Dual Citizenship Certification' },
    { field: 'Has_Power_of_Attorney__c', label: 'Has Power of Attorney (POA)?',        adds: 'Power of Attorney' },
    { field: 'Passport_Expired__c',      label: 'Passport expired or lost?',           adds: 'Lost Affidavit' }
];
const COMPANY_DECLARATIONS = [
    { field: 'Newly_Incorporated__c',          label: 'Newly incorporated?',                  adds: 'Form 6, Form 18 and Form 19' },
    { field: 'Shareholder_Over_10_Percent__c', label: 'A shareholder holds over 10%?',        adds: 'Customer Due Diligences of Shareholders' },
    { field: 'Form_13_20_40_Applicable__c',    label: 'Form 13 / 20 / 40 applicable?',        adds: 'Form 13 / 20 / 40' }
];

export default class DoaNewBuyerDetails extends LightningElement {
    @api recordId; // Receives Task ID or Case ID
    logoWhite = LOGO_WHITE;

    @track step = STEP_DOCUMENTS;

    @track buyerName = '';
    @track buyerEmail = '';
    @track buyerPhone = '';
    @track nic = '';
    @track declarations = {};
    buyerType = '';
    isSavingDeclaration = false;
    // The uploader is re-drawn after a tick adds a folder, so the new folder shows up in it
    showUploader = true;
    @track settlementType = '';
    @track pendingAmount = 0;
    @track interestAmount = 0;

    // Residential Address, held as the components of the New Buyer Address compound field
    @track street = '';
    @track city = '';
    @track stateCode = '';
    @track postalCode = '';
    @track countryCode = '';
    @track countryOptions = [];
    @track stateOptions = [];

    // Step 1
    @track documents = [];
    @track missingDocuments = [];
    documentsComplete = false;
    isCheckingDocuments = false;

    // Step 3
    @track receiptDate = null;
    @track receiptAmount = null;
    @track receiptType = '';
    @track modeOfPayment = '';
    @track referenceNumber = '';
    @track bank = '';
    @track remarks = '';
    hasOpportunity = false;
    currencyCode = 'LKR';

    resolvedCaseId = null;
    isLoading = false;
    isSaving = false;

    settlementOptions = [
        { label: 'Before DOA', value: 'Before DOA' },
        { label: 'On Date DOA', value: 'On Date DOA' }
    ];

    // Mirrors Receipt_Log__c.Type__c
    receiptTypeOptions = [
        { label: 'Credit', value: 'Credit' },
        { label: 'Debit', value: 'Debit' }
    ];

    // Receipt_Log__c.Mode_of_Payment__c's active values, read from the picklist (wiredModes)
    modeOptions = [];

    @wire(getObjectInfo, { objectApiName: RECEIPT_OBJECT })
    receiptInfo;

    @wire(getPicklistValues, { recordTypeId: '$receiptInfo.data.defaultRecordTypeId', fieldApiName: MODE_FIELD })
    wiredModes({ data }) {
        if (data) {
            this.modeOptions = data.values.map((v) => ({ label: v.label, value: v.value }));
        }
    }

    // State is dependent on country, so there is nothing to choose from until a country is picked
    get isStateDisabled() {
        return !this.countryCode;
    }

    get statePlaceholder() {
        return this.countryCode ? 'Select State / District' : 'Select a country first';
    }

    /* ===================== STEPS ===================== */

    // On Date DOA settles after the deed, so its receipt does not exist yet and the step never shows
    get needsReceipt() {
        return !!this.settlementType && this.settlementType !== 'On Date DOA';
    }

    get totalSteps() {
        return this.needsReceipt ? 3 : 2;
    }

    get isStepDocuments() { return this.step === STEP_DOCUMENTS; }
    get isStepBuyer()     { return this.step === STEP_BUYER; }
    get isStepReceipt()   { return this.step === STEP_RECEIPT; }

    get isLastStep() {
        return this.step === STEP_RECEIPT || (this.step === STEP_BUYER && !this.needsReceipt);
    }

    get pageTitle() {
        if (this.isStepDocuments) { return 'Upload Documents (Deed of Assignment)'; }
        if (this.isStepReceipt)   { return 'Receipt Details (Deed of Assignment)'; }
        return 'Capture New Buyer Details (Deed of Assignment)';
    }

    get stepLabel() {
        return `Step ${this.step} of ${this.totalSteps}`;
    }

    get steps() {
        const names = ['Documents', 'New Buyer Details'];
        if (this.needsReceipt) { names.push('Receipt Details'); }
        return names.map((label, index) => {
            const number = index + 1;
            let state = 'todo';
            if (number < this.step) { state = 'done'; }
            else if (number === this.step) { state = 'current'; }
            return { key: label, label, number, class: `wiz-step wiz-step_${state}` };
        });
    }

    get showBack() { return this.step > STEP_DOCUMENTS; }

    get nextLabel() { return this.isLastStep ? 'Save & Complete Task' : 'Next'; }

    get isNextDisabled() {
        return this.isSaving || this.isCheckingDocuments
            || (this.isStepDocuments && !this.documentsComplete);
    }

    /* ===================== STEP 1 ===================== */

    get documentRows() {
        return this.documents.map((doc, index) => ({
            key: `${index}-${doc.name}`,
            name: doc.name,
            required: !doc.folderReady ? 'Folder being made…' : (doc.mandatory ? 'Required' : 'Optional'),
            icon: doc.hasFile ? 'utility:check' : (doc.mandatory ? 'utility:close' : 'utility:dash'),
            variant: doc.hasFile ? 'success' : (doc.mandatory ? 'error' : ''),
            rowClass: doc.hasFile ? 'doc-row doc-row_ok' : (doc.mandatory ? 'doc-row doc-row_missing' : 'doc-row')
        }));
    }

    get hasDocuments() { return this.documents.length > 0; }

    get documentsSummary() {
        if (!this.documents.length) {
            return 'This case has no document checklist yet.';
        }
        if (this.documentsComplete) {
            return 'Every required document is in. You can move on.';
        }
        const n = this.missingDocuments.length;
        return `${n} required ${n === 1 ? 'document is' : 'documents are'} still missing: ${this.missingDocuments.join(', ')}.`;
    }

    get documentsSummaryClass() {
        return this.documentsComplete ? 'docs-summary docs-summary_ok' : 'docs-summary docs-summary_missing';
    }

    /* ===================== LOAD ===================== */

    connectedCallback() {
        if (this.recordId) {
            this.loadExistingData();
        }
    }

    async loadExistingData() {
        this.isLoading = true;
        try {
            const view = await getWizardData({ recordId: this.recordId });
            if (!view || !view.record) { return; }

            const data = view.record;
            this.resolvedCaseId = data.Id;
            this.hasOpportunity = view.hasOpportunity;
            this.currencyCode   = view.currencyCode || 'LKR';
            this.countryOptions = view.countries || [];
            this.stateOptions   = view.states || [];

            this.buyerName      = data.New_Buyer_Name__c || '';
            this.buyerEmail     = data.New_Buyer_Email__c || '';
            this.buyerPhone     = data.New_Buyer_Phone__c || '';
            this.nic            = data.National_Identity_Card__c || '';
            this.buyerType      = data.New_Buyer_Type__c || '';
            const ticks = {};
            [...INDIVIDUAL_DECLARATIONS, ...COMPANY_DECLARATIONS].forEach((d) => {
                ticks[d.field] = data[d.field] === true;
            });
            this.declarations = ticks;
            this.settlementType = data.Amount_Settlement_Type__c || '';
            this.pendingAmount  = data.Pending_Amount__c || 0;
            this.interestAmount = data.Interest_Amount__c || 0;

            this.street      = data.New_Buyer_Address__Street__s || '';
            this.city        = data.New_Buyer_Address__City__s || '';
            this.postalCode  = data.New_Buyer_Address__PostalCode__s || '';
            this.countryCode = data.New_Buyer_Address__CountryCode__s || '';
            this.stateCode   = this.countryCode ? (data.New_Buyer_Address__StateCode__s || '') : '';

            this.applyDocuments(view);

            // A receipt already recorded on this case is edited, never duplicated
            if (view.receipt) {
                this.receiptDate     = view.receipt.Receipt_Date__c || null;
                this.receiptAmount   = view.receipt.Amount__c != null ? view.receipt.Amount__c : null;
                this.receiptType     = view.receipt.Type__c || '';
                this.modeOfPayment   = view.receipt.Mode_of_Payment__c || '';
                this.referenceNumber = view.receipt.Reference_Number__c || '';
                this.bank            = view.receipt.Bank__c || '';
                this.remarks         = view.receipt.Remarks__c || '';
            }
        } catch (error) {
            this.showToast('Error', this.messageFrom(error, 'This screen could not be loaded.'), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    applyDocuments(view) {
        this.documents        = view.documents || [];
        this.missingDocuments = view.missingDocuments || [];
        this.documentsComplete = !!view.documentsComplete;
    }

    // The uploader is a separate component, so the checklist is re-read rather than guessed at
    async refreshDocuments(quiet) {
        this.isCheckingDocuments = true;
        try {
            this.applyDocuments(await getDocumentStatus({ recordId: this.recordId }));
            if (!quiet) {
                this.showToast(
                    this.documentsComplete ? 'Documents complete' : 'Still missing',
                    this.documentsSummary,
                    this.documentsComplete ? 'success' : 'warning'
                );
            }
        } catch (error) {
            this.showToast('Error', this.messageFrom(error, 'The checklist could not be re-read.'), 'error');
        } finally {
            this.isCheckingDocuments = false;
        }
    }

    handleRefreshDocuments() { this.refreshDocuments(false); }

    // A file was uploaded or deleted in the uploader below: re-read the checklist so Next follows it at once
    handleFilesChange() { this.refreshDocuments(true); }

    /* ===================== HANDLERS ===================== */

    handleNameChange(e) { this.buyerName = e.target.value; }
    handleEmailChange(e) { this.buyerEmail = e.target.value; }
    handlePhoneChange(e) { this.buyerPhone = e.target.value; }
    handleNicChange(e) { this.nic = e.target.value; }

    /* ===================== DECLARATIONS (step 1) ===================== */

    get isCompany() {
        return (this.buyerType || '').toLowerCase() === 'company';
    }

    get addressHeading() {
        return this.isCompany ? 'Registered Address' : 'Residential Address';
    }

    get declarationRows() {
        return (this.isCompany ? COMPANY_DECLARATIONS : INDIVIDUAL_DECLARATIONS).map((d) => ({
            ...d,
            checked: this.declarations[d.field] === true,
            help: `Adds ${d.adds} to the documents below.`
        }));
    }

    get declarationsIntro() {
        return this.isCompany
            ? 'Tick what applies to the company buying the unit. Each tick adds a document to the list below.'
            : 'Tick what applies to the new buyer. Each tick adds a document to the list below.';
    }

    // Saved at once, so the folder for the added document is made while the officer is still here
    async handleDeclarationChange(e) {
        const field = e.target.dataset.field;
        const value = e.target.checked;
        this.isSavingDeclaration = true;
        try {
            this.applyDocuments(await saveDeclaration({ recordId: this.recordId, fieldName: field, value }));
            this.declarations = { ...this.declarations, [field]: value };
            await this.waitForFolders();
        } catch (error) {
            e.target.checked = !value;
            this.showToast('Error', this.messageFrom(error, 'The declaration could not be saved.'), 'error');
        } finally {
            this.isSavingDeclaration = false;
        }
    }

    // Folders are made in the background (they are SharePoint folders), so the uploader is redrawn
    // once every folder the checklist now names exists - or after about half a minute regardless.
    async waitForFolders() {
        for (let attempt = 0; attempt < 12; attempt++) {
            if (this.documents.every((doc) => doc.folderReady)) {
                break;
            }
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            await new Promise((resolve) => { setTimeout(resolve, 2500); });
            this.applyDocuments(await getDocumentStatus({ recordId: this.recordId }));
        }
        this.showUploader = false;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        await new Promise((resolve) => { setTimeout(resolve, 0); });
        this.showUploader = true;
    }
    handleSettlementChange(e) { this.settlementType = e.detail.value; }
    handlePendingAmountChange(e) { this.pendingAmount = Number(e.target.value) || 0; }
    handleInterestAmountChange(e) { this.interestAmount = Number(e.target.value) || 0; }

    handleStreetChange(e) { this.street = e.target.value; }
    handleCityChange(e) { this.city = e.target.value; }
    handlePostalCodeChange(e) { this.postalCode = e.target.value; }
    handleStateChange(e) { this.stateCode = e.detail.value; }

    handleReceiptDateChange(e) { this.receiptDate = e.target.value; }
    handleReceiptAmountChange(e) { this.receiptAmount = e.target.value === '' ? null : Number(e.target.value); }
    handleReceiptTypeChange(e) { this.receiptType = e.detail.value; }
    handleModeChange(e) { this.modeOfPayment = e.detail.value; }
    handleReferenceChange(e) { this.referenceNumber = e.target.value; }
    handleBankChange(e) { this.bank = e.target.value; }
    handleRemarksChange(e) { this.remarks = e.target.value; }

    async handleCountryChange(e) {
        this.countryCode = e.detail.value;
        // The state that was chosen belongs to the old country, so it goes with it
        this.stateCode = '';
        this.stateOptions = this.countryCode
            ? (await getStateOptions({ countryCode: this.countryCode }) || [])
            : [];
    }

    /* ===================== NAVIGATION ===================== */

    async handleNext() {
        if (this.isStepDocuments) {
            // Re-read rather than trust what was on screen: the files went up through another component
            await this.refreshDocuments(true);
            if (!this.documentsComplete) {
                this.showToast('Documents incomplete', this.documentsSummary, 'warning');
                return;
            }
            this.step = STEP_BUYER;
            return;
        }

        if (this.isStepBuyer) {
            const missing = this.validateVisibleFields();
            if (missing.length) {
                this.showToast('Validation Error', 'Please complete: ' + missing.join(', ') + '.', 'error');
                return;
            }
            if (this.needsReceipt) {
                if (!this.hasOpportunity) {
                    this.showToast('No booking on this case',
                        'The receipt has to be tagged to a booking, but this case has no Opportunity. '
                        + 'Set it on the case first.', 'error');
                    return;
                }
                this.step = STEP_RECEIPT;
                return;
            }
            this.handleSubmit();
            return;
        }

        this.handleSubmit();
    }

    handleBack() {
        if (this.isStepReceipt) { this.step = STEP_BUYER; return; }
        if (this.isStepBuyer)   { this.step = STEP_DOCUMENTS; }
    }

    /* ===================== VALIDATION ===================== */

    // Only what is on screen right now: a hidden step's inputs are not in the DOM to be checked
    validateVisibleFields() {
        const missing = [];
        let firstInvalid = null;
        this.template.querySelectorAll('lightning-input, lightning-textarea, lightning-combobox')
            .forEach((field) => {
                if (!field.checkValidity()) {
                    field.reportValidity();
                    missing.push(field.label);
                    if (!firstInvalid) { firstInvalid = field; }
                }
            });

        if (this.isStepBuyer && !this.settlementType) {
            const combo = this.template.querySelector('[data-id="settlement"]');
            if (combo) {
                combo.reportValidity();
                if (!missing.includes(combo.label)) { missing.push(combo.label); }
                if (!firstInvalid) { firstInvalid = combo; }
            }
        }

        if (firstInvalid) { firstInvalid.focus(); }
        return missing;
    }

    /* ===================== SAVE ===================== */

    async handleSubmit() {
        const missing = this.validateVisibleFields();
        if (missing.length) {
            this.showToast('Validation Error', 'Please complete: ' + missing.join(', ') + '.', 'error');
            return;
        }

        this.isSaving = true;

        const casePayload = {
            sobjectType: 'Case',
            New_Buyer_Name__c:         this.buyerName,
            New_Buyer_Email__c:        this.buyerEmail,
            New_Buyer_Phone__c:        this.buyerPhone,
            National_Identity_Card__c: this.nic,
            Amount_Settlement_Type__c: this.settlementType,
            Pending_Amount__c:         this.pendingAmount,
            Interest_Amount__c:        this.interestAmount,
            // The compound address field itself cannot be written to, only its components
            New_Buyer_Address__Street__s:      this.street,
            New_Buyer_Address__City__s:        this.city,
            New_Buyer_Address__StateCode__s:   this.stateCode,
            New_Buyer_Address__PostalCode__s:  this.postalCode,
            New_Buyer_Address__CountryCode__s: this.countryCode
        };

        const receiptPayload = this.needsReceipt ? {
            sobjectType: 'Receipt_Log__c',
            Receipt_Date__c:     this.receiptDate,
            Amount__c:           this.receiptAmount,
            Type__c:             this.receiptType,
            Mode_of_Payment__c:  this.modeOfPayment,
            Reference_Number__c: this.referenceNumber,
            Bank__c:             this.bank,
            Remarks__c:          this.remarks
        } : null;

        try {
            const savedCaseId = await saveBuyerDetailsAndCloseTask({
                recordId: this.recordId,
                caseData: casePayload,
                receiptData: receiptPayload
            });

            const recordsToNotify = [{ recordId: this.recordId }];
            const targetCaseId = savedCaseId || this.resolvedCaseId;
            if (targetCaseId && targetCaseId !== this.recordId) {
                recordsToNotify.push({ recordId: targetCaseId });
            }
            await notifyRecordUpdateAvailable(recordsToNotify);

            this.dispatchEvent(new RefreshEvent());

            this.showToast('Success', this.needsReceipt
                ? 'New Buyer details and receipt saved. Verification Task completed.'
                : 'New Buyer details saved & Verification Task completed!', 'success');

            this.handleCancel();

        } catch (error) {
            this.showToast('Error', this.messageFrom(error, 'Error saving details.'), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    handleCancel() {
        this.dispatchEvent(new CloseActionScreenEvent());
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
        this.dispatchEvent(new CustomEvent('cancel', { bubbles: true, composed: true }));
    }

    messageFrom(error, fallback) {
        return error?.body?.message || error?.message || fallback;
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}