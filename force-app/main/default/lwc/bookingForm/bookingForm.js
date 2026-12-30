import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { NavigationMixin, CurrentPageReference } from 'lightning/navigation';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import { getObjectInfo, getPicklistValues } from 'lightning/uiObjectInfoApi';
import { IsConsoleNavigation, getFocusedTabInfo, closeTab } from 'lightning/platformWorkspaceApi';
import ACCOUNT_OBJECT from '@salesforce/schema/Account';
import CONTACT_OBJECT from '@salesforce/schema/Contact';
import GENDER_FIELD from '@salesforce/schema/Account.Gender__c';
import SALUTATION_FIELD from '@salesforce/schema/Contact.Salutation';
import TASK_WHATID from '@salesforce/schema/Task.WhatId';
import getBookingFormData from '@salesforce/apex/BookingFormController.getBookingFormData';
import saveBookingForm from '@salesforce/apex/BookingFormController.saveBookingForm';
import deleteApplicant from '@salesforce/apex/BookingFormController.deleteApplicant';
import prepareApplicantDocument from '@salesforce/apex/BookingFormController.prepareApplicantDocument';
import recordApplicantDocument from '@salesforce/apex/BookingFormController.recordApplicantDocument';
import { uploadFileToFolder, MAX_FILE_SIZE, loadMaxFileSize, sizeLabel } from 'c/sharePointUploader';

const COUNTRY_FIELD = { objectApiName: 'Account', fieldApiName: 'BillingCountryCode' };
const STATE_FIELD = { objectApiName: 'Account', fieldApiName: 'BillingStateCode' };

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const PHONE_RE = /^[0-9+()\-.\s]{5,25}$/;
const PHOTO_MIN = 20 * 1024;
const PHOTO_MAX = 200 * 1024;

const STAGE_SPA = 'spa creation';
const DOC_EXTENSIONS = ['pdf', 'jpg', 'jpeg', 'png'];

const COMM_MAP = { street: 'cStreet', city: 'cCity', country: 'cCountry', stateProvince: 'cState', postalCode: 'cPostalCode' };

const DATA_FIELDS = ['salutation', 'firstName', 'lastName', 'gender', 'dateOfBirth', 'accountPhone', 'contactPhone','accountEmail', 'contactEmail', 'tin', 'passport','nationality','street', 'city', 'country', 'stateProvince', 'postalCode','cStreet', 'cCity', 'cCountry', 'cState', 'cPostalCode'];

export default class BookingForm extends NavigationMixin(LightningElement) {
    @wire(IsConsoleNavigation) isConsole;
    taskId;

    @wire(CurrentPageReference)
    handlePageRef(ref) {
        const s = ref?.state;
        if (!s) return;
        const id = s.c__recordId;
        if (!id) {
            if (!this._recordId) this.isLoading = false;
            return;
        }
        if (s.c__objectApiName === 'Task' || id.startsWith('00T')) this.taskId = id;
        else this.recordId = id;
    }

    @wire(getRecord, { recordId: '$taskId', fields: [TASK_WHATID] })
    wiredTask({ data, error }) {
        if (data) {
            const whatId = getFieldValue(data, TASK_WHATID);
            if (whatId && whatId.startsWith('006')) {
                this.recordId = whatId;
            } else {
                this.loadError = 'This task is not linked to an Opportunity.';
                this.isLoading = false;
            }
        } else if (error) {
            this.loadError = this.errMsg(error, 'Unable to read the task.');
            this.isLoading = false;
        }
    }


    _recordId;
    _openedAt;
    @api
    get recordId() { return this._recordId; }
    set recordId(value) {
        if (!value) return;
        if (value.startsWith('00T')) { this.taskId = value; return; } 
        if (value !== this._recordId) {
            this._recordId = value;
            this.loadData();
        }
    }
    @api
    get openedAt() { return this._openedAt; }
    set openedAt(v) {
        const changed = v !== this._openedAt;
        this._openedAt = v;
        if (changed && this.hasLoaded && this._recordId && !this.isSubmitting) this.loadData();
    }

    isLoading = true; 
    isSubmitting = false;
    isDeleting = false;
    loadError;
    hasLoaded = false;
    applicationDate;
    dateDirty = false;
    dateError;
    unit = {};
    stageName;
    documentsOpen = false;
    accountEmailEnabled = false;
    usesAddressCodes = false;
    applicants = [];
    activeKey = null;
    confirm = null; 
    noPrimaryNotice = false;
    uploadingDocKey = null;
    uploadProgress = 0;
    docMaxBytes = MAX_FILE_SIZE;

    connectedCallback() {
        // the largest checklist file: the SharePoint setting's Max Upload MB
        loadMaxFileSize().then((bytes) => { this.docMaxBytes = bytes; });
    }
    _seq = 0;

    @wire(getObjectInfo, { objectApiName: ACCOUNT_OBJECT }) accountInfo;
    @wire(getObjectInfo, { objectApiName: CONTACT_OBJECT }) contactInfo;
    get accountRecordTypeId() { return this.accountInfo?.data?.defaultRecordTypeId; }
    get contactRecordTypeId() { return this.contactInfo?.data?.defaultRecordTypeId; }

    @wire(getPicklistValues, { recordTypeId: '$accountRecordTypeId', fieldApiName: GENDER_FIELD }) genderPicklist;
    @wire(getPicklistValues, { recordTypeId: '$contactRecordTypeId', fieldApiName: SALUTATION_FIELD }) salutationPicklist;
    @wire(getPicklistValues, { recordTypeId: '$accountRecordTypeId', fieldApiName: COUNTRY_FIELD }) countryPicklist;
    @wire(getPicklistValues, { recordTypeId: '$accountRecordTypeId', fieldApiName: STATE_FIELD }) statePicklist;

    static toOptions(data) {return (data?.values || []).map((v) => ({ label: v.label, value: v.value }));}
    stateOptionsFor(country) {
        const data = this.statePicklist?.data;
        if (!data || !country) return [];
        const idx = data.controllerValues?.[country];
        if (idx === undefined) return [];
        return data.values.filter((v) => v.validFor.includes(idx)).map((v) => ({ label: v.label, value: v.value }));
    }
    static withSelected(options, value, placeholder) {
        return [{ label: placeholder, value: '', selected: !value }].concat(options.map((o) => ({ ...o, selected: o.value === value })));
    }
    static radioGroup(options, name, value) {
        const items = options.map((o) => ({ label: o.label, value: o.value, checked: o.value === value }));
        return { name, items, empty: items.length === 0 };
    }

    get isReady() { return this.hasLoaded && !this.loadError; }
    get noRecord() { return !this.isLoading && !this._recordId && !this.loadError; }
    get isBusy() { return this.isSubmitting || this.isDeleting || this.isLoading || !!this.uploadingDocKey; }
    get submitLabel() { return this.isSubmitting ? 'Submitting...' : 'Submit'; }
    get hasUnsavedChanges() {return this.dateDirty || this.applicants.some((a) => a.dirty || (a.isNew && a.accountId));}
    get isSpaStage() { return (this.stageName || '').trim().toLowerCase() === STAGE_SPA; }
    /** SW 18: SPA documents are collected while Collect Documents for SPA is open, or at SPA Creation. */
    get showDocuments() { return this.documentsOpen === true || this.isSpaStage; }
    get topClass() { return this.isSpaStage ? 'bf-top' : 'bf-top bf-top_single'; }

    get applicantViews() {
        const salutations = BookingForm.toOptions(this.salutationPicklist?.data);
        const genders = BookingForm.toOptions(this.genderPicklist?.data);
        const countries = BookingForm.toOptions(this.countryPicklist?.data);
        return this.applicants.map((a, i) => {
            const open = a.key === this.activeKey;
            const title = `Applicant ${i + 1} Details`;
            const pStates = this.stateOptionsFor(a.country);
            const cStates = this.stateOptionsFor(a.cCountry);
            const R = BookingForm.radioGroup;
            const S = BookingForm.withSelected;
            return {
                ...a,
                title,
                isOpen: open,
                ariaExpanded: String(open),
                panelId: `panel-${a.key}`,
                caretClass: open ? 'bf-caret bf-caret_open' : 'bf-caret',
                canDelete: !a.isPrimary,
                deleteLabel: `Delete ${title.replace(' Details', '')}`,
                badge: a.isPrimary ? 'Primary' : null,
                isExisting: !a.isNew,
                generalError: a.errors.general,
                accountError: a.errors.accountId,
                salutationOpts: S(salutations, a.salutation, 'Salutation'),
                countryOpts: S(countries, a.country, 'Select an Option'),
                cCountryOpts: S(countries, a.cCountry, 'Select an Option'),
                stateOpts: S(pStates, a.stateProvince, 'Select an Option'),
                cStateOpts: S(cStates, a.cState, 'Select an Option'),
                stateDisabled: pStates.length === 0,
                cStateDisabled: a.sameAddress || cStates.length === 0,
                genderRadio: R(genders, `${a.key}-gender`, a.gender),
                docTitle: `Upload Applicant ${i + 1} Documents`,
                docHeading: `SPA Documents${a.accountName ? ' - ' + a.accountName : ''}`,
                docsDisabled: a.isNew || !!this.uploadingDocKey,
                docsDisabledReason: a.isNew ? 'Submit this applicant first, then upload documents.' : null,
                docError: a.docError,
                documentsProblem: a.documentsProblem,
                // SW 19: this applicant's SPA list for their customer type, with what is in and what is still to come
                documents: a.documents || [],
                uploadingName: this.uploadingDocKey && this.uploadingDocKey.startsWith(`${a.key}|`)
                    ? this.uploadingDocKey.substring(a.key.length + 1) : null,
                uploadProgress: this.uploadProgress,
                docMaxLabel: sizeLabel(this.docMaxBytes)
            };
        });
    }

    get confirmTitle() { return this.confirm?.type === 'delete' ? 'Delete applicant?' : 'Discard unsaved changes?'; }
    get confirmMessage() {return this.confirm?.type === 'delete' ? 'This removes the applicant from the Opportunity. The Account and Contact are not deleted.' : 'You have changes that have not been saved. Cancelling will discard them.';}
    get confirmButtonLabel() { return this.confirm?.type === 'delete' ? 'Delete' : 'Discard Changes'; }

    applyData(d) {
        this.applicationDate = d.applicationDate;
        this.stageName = d.stageName;
        this.documentsOpen = d.documentsOpen === true;
        this.dateDirty = false;
        this.dateError = undefined;
        this.accountEmailEnabled = d.accountEmailEnabled;
        this.usesAddressCodes = d.usesAddressCodes;
        const na = (v) => (v === undefined || v === null || v === '' ? '—' : v);
        const num = d.unitNumber;
        const typ = d.unitType;
        this.unit = {
            projectName: na(d.projectName),
            unitNumberType: num && typ ? `${num} / ${typ}` : na(num || typ),
            area: d.superBuiltUpArea === undefined || d.superBuiltUpArea === null ? '—' : new Intl.NumberFormat().format(d.superBuiltUpArea)
        };
        this.applicants = (d.applicants || []).map((x) => this.fromDto(x));
        this.noPrimaryNotice = this.applicants.length === 0;
        if (this.applicants.length === 0) {
            this.applicants = [this.blankApplicant()];
        }
        this.activeKey = null;
        this.hasLoaded = true;
    }

    async loadData() {
        if (!this._recordId) return;
        this.isLoading = true;
        this.loadError = undefined;
        try {
            const d = await getBookingFormData({ opportunityId: this._recordId });
            this.applyData(d);
        } catch (e) {
            this.loadError = this.errMsg(e, 'Unable to load the booking form.');
        } finally {
            this.isLoading = false;
        }
    }

    blankApplicant() {
        this._seq += 1;
        const a = {
            key: `new-${this._seq}`, applicantId: null, isNew: true, isPrimary: false,
            accountId: null, contactId: null, accountName: null, warning: null,
            dirty: false, errors: {}, sameAddress: false,
            photoPreview: null, photoBase64: null, photoFileName: null, photoContentType: null,
            photoChanged: false, photoError: null, docError: null
        };
        DATA_FIELDS.forEach((f) => { a[f] = null; });
        return a;
    }
    fromDto(dto, existing) {
        const a = existing ? { ...existing } : this.blankApplicant();
        a.applicantId = dto.applicantId || null;
        a.isNew = !dto.applicantId;
        a.isPrimary = !!dto.isPrimary;
        a.accountId = dto.accountId || null;
        a.contactId = dto.contactId || null;
        a.accountName = dto.accountName || null;
        a.warning = dto.warning || null;
        a.documents = dto.documents || [];
        a.documentsProblem = dto.documentsProblem || null;
        if (dto.applicantId) a.key = dto.applicantId;
        DATA_FIELDS.forEach((f) => { a[f] = dto[f] ?? null; });
        const pairs = Object.entries(COMM_MAP);
        const inferred = pairs.some(([p]) => a[p]) && pairs.every(([p, c]) => (a[p] || '') === (a[c] || ''));
        a.sameAddress = dto.sameAsPermanent === null || dto.sameAsPermanent === undefined ? inferred : !!dto.sameAsPermanent;
        a.dirty = false;
        a.errors = {};
        return a;
    }
    patch(key, changes) {
        this.applicants = this.applicants.map((a) => (a.key === key ? { ...a, ...changes } : a));
    }
    find(key) { return this.applicants.find((a) => a.key === key); }
    payloadFor(list) {
        return list.map((a) => {
            const p = { clientKey: a.key, applicantId: a.applicantId, accountId: a.accountId, contactId: a.contactId,sameAsPermanent: !!a.sameAddress };
            DATA_FIELDS.forEach((f) => { p[f] = a[f] === '' ? null : a[f]; });
            if (a.photoChanged && a.photoBase64) {
                p.photoBase64 = a.photoBase64;
                p.photoFileName = a.photoFileName;
                p.photoContentType = a.photoContentType;
            }
            return p;
        });
    }

    handleToggle(event) {
        const key = event.currentTarget.dataset.key;
        this.activeKey = this.activeKey === key ? null : key;
    }

    handleDateChange(event) {
        this.applicationDate = event.currentTarget.value;
        this.dateDirty = true;
        this.dateError = undefined;
    }

    handleFieldChange(event) {
        const { key, field } = event.currentTarget.dataset;
        const a = this.find(key);
        if (!a) return;
        const raw = event.currentTarget.value;
        const value = raw === '' ? null : raw;
        if (a[field] === value) return;

        const errors = { ...a.errors };
        delete errors[field];
        const changes = { [field]: value, errors, dirty: true };

        if (field === 'country' && !this.stateOptionsFor(value).some((o) => o.value === a.stateProvince)) {
            changes.stateProvince = null;
        }
        if (field === 'cCountry' && !this.stateOptionsFor(value).some((o) => o.value === a.cState)) {
            changes.cState = null;
        }
        if (a.sameAddress && COMM_MAP[field]) {
            const merged = { ...a, ...changes };
            Object.entries(COMM_MAP).forEach(([p, c]) => { changes[c] = merged[p]; });
        }
        this.patch(key, changes);
    }

    handleSameAddress(event) {
        const key = event.currentTarget.dataset.key;
        const checked = event.currentTarget.checked;
        const a = this.find(key);
        if (!a) return;
        const changes = { sameAddress: checked, dirty: true };
        if (checked) Object.entries(COMM_MAP).forEach(([p, c]) => { changes[c] = a[p]; });
        this.patch(key, changes);
    }

    handlePhotoSelected(event) {
        const input = event.currentTarget;
        const key = input.dataset.key;
        const file = input.files && input.files[0];
        if (!file) return;
        let problem = null;
        if (!file.type || !file.type.startsWith('image/')) problem = 'Choose an image file.';
        else if (file.size < PHOTO_MIN || file.size > PHOTO_MAX) problem = 'File size should be between 20Kb and 200Kb.';
        if (problem) {
            input.value = '';
            this.patch(key, { photoError: problem });
            return;
        }
        const reader = new FileReader();
        reader.onload = () => {
            const dataUrl = String(reader.result);
            this.patch(key, {
                photoPreview: dataUrl,
                photoBase64: dataUrl.substring(dataUrl.indexOf(',') + 1),
                photoFileName: file.name,
                photoContentType: file.type,
                photoChanged: true,
                photoError: null,
                dirty: true
            });
        };
        reader.onerror = () => this.patch(key, { photoError: 'The file could not be read.' });
        reader.readAsDataURL(file);
    }
    handlePhotoRemove(event) {
        this.patch(event.currentTarget.dataset.key, {
            photoPreview: null, photoBase64: null, photoFileName: null, photoContentType: null,
            photoChanged: false, photoError: null
        });
    }

    // SW 19: files chosen in an applicant's SPA checklist go to the customer's My Documents in SharePoint, one by one
    // and in pieces, the same way as the Opportunity's Document List (c/sharePointUploader)
    async handleDocUpload(event) {
        const key = event.currentTarget.dataset.key;
        const { documentType: type, files } = event.detail;
        const a = this.find(key);
        if (!a || !a.applicantId || !files || !files.length || this.uploadingDocKey) return;

        this.patch(key, { docError: null });
        const problems = [];
        let uploaded = 0;
        this.uploadingDocKey = `${key}|${type}`;
        try {
            const maxBytes = await loadMaxFileSize();
            this.docMaxBytes = maxBytes;
            const ids = { opportunityId: this._recordId, applicantId: a.applicantId, accountId: a.accountId, documentType: type };
            for (const file of files) {
                const extension = (file.name.split('.').pop() || '').toLowerCase();
                if (!file.name.includes('.') || !DOC_EXTENSIONS.includes(extension)) {
                    problems.push(`${file.name}: only PDF, JPG, JPEG or PNG files are allowed.`);
                    continue;
                }
                if (file.size > maxBytes) { problems.push(`${file.name}: must be ${sizeLabel(maxBytes)} or smaller.`); continue; }
                this.uploadProgress = 0;
                try {
                    // 1. may it go on this list, and into which folder
                    // eslint-disable-next-line no-await-in-loop
                    const target = await prepareApplicantDocument({ ...ids, fileName: file.name, fileSize: file.size });
                    if (!target.success) { problems.push(`${file.name}: ${target.message}`); continue; }
                    // 2. the file itself, straight to SharePoint in pieces
                    // eslint-disable-next-line no-await-in-loop
                    const saved = await uploadFileToFolder({
                        documentId: target.folderId,
                        file,
                        onProgress: (percent) => { this.uploadProgress = percent; }
                    });
                    // 3. recorded against its checklist item; the refreshed list comes back
                    // eslint-disable-next-line no-await-in-loop
                    const res = await recordApplicantDocument({ ...ids, subDocumentId: saved.subDocumentId });
                    if (res.success) {
                        uploaded++;
                        if (Array.isArray(res.documents)) this.patch(key, { documents: res.documents });
                    } else {
                        problems.push(`${file.name}: ${res.message}`);
                    }
                } catch (e) {
                    problems.push(`${file.name}: ${this.errMsg(e, 'Upload failed.')}`);
                }
            }
        } finally {
            this.uploadingDocKey = null;
            this.uploadProgress = 0;
        }
        if (problems.length) this.patch(key, { docError: problems.join(' ') });
        if (uploaded) this.toast('Document uploaded', `${type}: ${uploaded} file${uploaded > 1 ? 's' : ''} uploaded.`, 'success');
    }

    validateApplicant(a) {
        const e = {};
        if (!a.isNew) { 
            if (!a.accountId) { e.accountId = 'Select an Account for this applicant.'; return e; }
            if (!a.contactId) e.general = 'The selected Account has no Contact. Add a Contact to the Account first.';
        }
        if (!a.lastName || !a.lastName.trim()) e.lastName = 'Last name is required.';
        if (!a.firstName || !a.firstName.trim()) e.firstName = 'First name is required.';
        if (a.contactEmail && !EMAIL_RE.test(a.contactEmail.trim())) e.contactEmail = 'Enter a valid email address.';
        if (a.accountEmail && !EMAIL_RE.test(a.accountEmail.trim())) e.accountEmail = 'Enter a valid email address.';
        if (a.accountPhone && !PHONE_RE.test(a.accountPhone.trim())) e.accountPhone = 'Enter a valid phone number.';
        if (a.contactPhone && !PHONE_RE.test(a.contactPhone.trim())) e.contactPhone = 'Enter a valid phone number.';
        if (a.dateOfBirth && new Date(a.dateOfBirth) > new Date()) e.dateOfBirth = 'Date of birth cannot be in the future.';
        return e;
    }

    validateAll() {
        let firstInvalid = null;
        const seen = new Set();
        this.dateError = this.applicationDate ? undefined : 'Application date is required.';
        this.applicants = this.applicants.map((a) => {
            const errors = this.validateApplicant(a);
            if (a.accountId) {
                if (seen.has(a.accountId)) errors.accountId = 'The same Account is used for more than one applicant.';
                seen.add(a.accountId);
            }
            if (Object.keys(errors).length && !firstInvalid) firstInvalid = a.key;
            return { ...a, errors };
        });
        if (firstInvalid) this.activeKey = firstInvalid;
        return !firstInvalid && !this.dateError;
    }

    async handleSubmit() {
        if (this.isSubmitting) return;
        this.isSubmitting = true;
        try {
            if (!this.validateAll()) {
                this.toast('Check the form', 'Some required fields are missing or invalid.', 'error');
                return;
            }
            const res = await saveBookingForm({
                opportunityId: this._recordId,
                applicationDate: this.applicationDate,
                applicantsJson: JSON.stringify(this.payloadFor(this.applicants))
            });
            if (res.success) {
                if (res.data) this.applyData(res.data); 
                this.toast('Booking form saved', 'The booking form was saved successfully.', 'success');
                await this.navigateBack();
            } else {
                this.applyServerErrors(res.errors);
                this.toast('Unable to submit', res.message || 'Saving failed.', 'error');
            }
        } catch (e) {
            this.toast('Unable to submit', this.errMsg(e), 'error');
        } finally {
            this.isSubmitting = false;
        }
    }

    applyServerErrors(errors) {
        if (!errors || !errors.length) return;
        if (errors.some((x) => x.field === 'applicationDate')) {
            this.dateError = errors.find((x) => x.field === 'applicationDate').message;
        }
        let first = null;
        this.applicants = this.applicants.map((a) => {
            const mine = errors.filter((x) => x.clientKey === a.key);
            if (!mine.length) return a;
            if (!first) first = a.key;
            const map = {};
            mine.forEach((x) => { map[x.field] = x.message; });
            return { ...a, errors: map };
        });
        if (first) this.activeKey = first;
    }

    handleAddApplicant() {
        const pending = this.applicants.find((a) => a.isNew && !a.dirty);
        if (pending) { 
            this.activeKey = pending.key;
            this.toast('Applicant already added', 'Fill in the details of the new applicant first.', 'info');
            return;
        }
        this.applicants = [...this.applicants, this.blankApplicant()];
        this.noPrimaryNotice = false;
    }

    handleDeleteClick(event) {
        const key = event.currentTarget.dataset.key;
        const a = this.find(key);
        if (!a) return;
        if (a.isNew) { this.removeLocal(key); return; } 
        this.confirm = { type: 'delete', key };
    }
    removeLocal(key) {
        this.applicants = this.applicants.filter((a) => a.key !== key);
        if (this.activeKey === key) this.activeKey = null;
    }

    handleCancel() {
        if (this.hasUnsavedChanges) { this.confirm = { type: 'cancel' }; return; }
        this.navigateBack();
    }

    async navigateBack() {
        let tabId;
        if (this.isConsole) {
            try { tabId = (await getFocusedTabInfo()).tabId; } catch (e) { tabId = undefined; }
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: this._recordId, objectApiName: 'Opportunity', actionName: 'view' }
        });
        if (tabId) {
            try { await closeTab(tabId); } catch (e) { /* tab already closed */ }
        }
    }

    handleConfirmCancel() { this.confirm = null; }
    handleModalKey(event) { if (event.key === 'Escape') this.confirm = null; }
    async handleConfirmOk() {
        const c = this.confirm;
        this.confirm = null;
        if (!c) return;
        if (c.type === 'cancel') { this.navigateBack(); return; }
        this.isDeleting = true;
        try {
            const res = await deleteApplicant({ applicantId: this.find(c.key)?.applicantId, opportunityId: this._recordId });
            if (res.success) {
                this.removeLocal(c.key);
                this.toast('Applicant deleted', res.message, 'success');
            } else {
                this.toast('Unable to delete', res.message, 'error');
            }
        } catch (e) {
            this.toast('Unable to delete', this.errMsg(e), 'error');
        } finally {
            this.isDeleting = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    errMsg(e, fallback = 'An unexpected error occurred.') {
        const body = e?.body;
        if (Array.isArray(body)) return body.map((b) => b.message).join(', ');
        return body?.message || e?.message || fallback;
    }
}