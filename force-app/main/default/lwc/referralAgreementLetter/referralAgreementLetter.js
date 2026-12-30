import { LightningElement, api, wire } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getAccountInfo from '@salesforce/apex/DocGenController.getAccountInfo';
import getProjects from '@salesforce/apex/DocGenController.getProjects';
import generateReferralDocument from '@salesforce/apex/DocGenController.generateReferralDocument';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';
import saveReferralContract from '@salesforce/apex/DocGenController.saveReferralContract';
import uploadReferralAgreement from '@salesforce/apex/DocGenController.uploadReferralAgreement';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';
import { RefreshEvent } from 'lightning/refresh';

const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

export default class ReferralAgreementLetter extends LightningElement {
    @api recordId;

    accountInfo;
    projectOptions = [];
    projectId;
    referralFee;
    paymentFrequency;
    projectSearchTerm = '';
    showProjectDropdown = false;

    isConnected = false;
    showPreviewStep = false;
    isLoading = false;
    hasPreview = false;
    errorMessage;
    loadingMessage = 'Preparing document...';
    dgpId;
    uploadedDgpId;
    pollCount = 0;
    pollTimer;
    pdfUrl;

    connectedCallback() { this.isConnected = true; }
    disconnectedCallback() { this.isConnected = false; this.clearTimer(); }

    @wire(getAccountInfo, { accountId: '$recordId' })
    wiredAccount({ data }) { if (data) { this.accountInfo = data; } }

    @wire(getProjects)
    wiredProjects({ data, error }) {
        if (data) {
            this.projectOptions = data.map(p => ({
                label: p.Name,
                value: p.Id
            }));
        } else if (error) {
            this.showError(this.getErrorMessage(error));
        }
    }
    // Filter projects based on search text
    get filteredProjectOptions() {
        if (!this.projectSearchTerm) {
            return this.projectOptions;
        }

        const searchKey = this.projectSearchTerm.toLowerCase();

        return this.projectOptions.filter(project =>
            project.label.toLowerCase().includes(searchKey)
        );
    }

    get hasProjectOptions() {
        return this.filteredProjectOptions.length > 0;
    }

    // Open dropdown
    handleProjectFocus() {
        this.showProjectDropdown = true;
    }

    // Search project
    handleProjectSearch(event) {
        this.projectSearchTerm = event.target.value;
        this.projectId = undefined;
        this.showProjectDropdown = true;
    }

    // Select project
    handleProjectSelect(event) {
        const selectedId = event.currentTarget.dataset.id;
        const selectedName = event.currentTarget.dataset.name;

        this.projectId = selectedId;
        this.projectSearchTerm = selectedName;
        this.showProjectDropdown = false;
    }

    // Prevent input from losing focus before option selection
    handleOptionMouseDown(event) {
        event.preventDefault();
    }

    // Close dropdown
    handleProjectBlur() {
        setTimeout(() => {
            this.showProjectDropdown = false;
        }, 200);
    }

    // ---------- getters ----------
    get registrationType() { return this.accountInfo ? this.accountInfo.registrationType || 'Not set' : ''; }
    get isCompany() { return (this.accountInfo?.registrationType || '').toLowerCase().includes('company'); }
    get generateLabel() { return this.isCompany ? 'Generate Company Document' : 'Generate Individual Document'; }
    get formClass() { return this.showPreviewStep ? 'slds-hide' : ''; }
    get isSendDisabled() { return !this.hasPreview || this.isLoading; }
    // A channel partner's document is their agent contract: Create Contract saves it as their Contract
    get isPartnerContract() { return !!(this.accountInfo && this.accountInfo.isChannelPartner); }
    get isAllowedRecordType() {return this.accountInfo && (this.accountInfo.isChannelPartner || this.accountInfo.isCustomer);  }
    get notAllowedRecordType() { return this.accountInfo && !this.isAllowedRecordType; }
    get isGenerateDisabled() {return !this.accountInfo ||  !this.isAllowedRecordType ||   !this.projectId; }

    // ---------- inputs ----------
    handleProject(e) { this.projectId = e.detail.value; }
    // handleStart(e) { this.startDate = e.target.value; }
    // handleEnd(e) { this.endDate = e.target.value; }
    // handleFee(e) { this.referralFee = e.target.value; }
    handleFrequency(e) { this.paymentFrequency = e.target.value; }

    handleBack() { this.resetPreview(); this.showPreviewStep = false; }

    resetPreview() {
        this.clearTimer();
        this.dgpId = undefined;
        this.pdfUrl = undefined;
        this.hasPreview = false;
        this.isLoading = false;
        this.errorMessage = undefined;
    }

    // ---------- generation ----------
    async handleGenerate() {
        this.resetPreview();
        this.showPreviewStep = true;
        this.isLoading = true;
        this.loadingMessage = 'Generating document...';
        try {
            const result = await generateReferralDocument({
                accountId: this.recordId,
                projectId: this.projectId,
                // startDate: this.startDate,
                // endDate: this.endDate,
                // referralFee: this.referralFee ? Number(this.referralFee) : null,
                paymentFrequency: this.paymentFrequency
            });
            if (!this.isConnected) return;
            if (!result || !result.isSuccess || !result.dgpId) {
                throw new Error(result?.errorMessage || 'Unable to start document generation.');
            }
            this.dgpId = result.dgpId;
            this.pollCount = 0;
            await this.checkStatus();
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        }
    }

    async checkStatus() {
        if (!this.isConnected || !this.dgpId) return;
        try {
            this.loadingMessage = 'Waiting for the document to be generated...';
            const res = await getStatus({ dgpId: this.dgpId });
            if (!this.isConnected) return;
            if (res.status === 'Success') { await this.loadPreview(); return; }
            if (res.status === 'Failure') {
                throw new Error('Document generation failed. ' + (res.message || 'Check the DGP record.'));
            }
            this.pollCount += 1;
            if (this.pollCount >= MAX_POLL_ATTEMPTS) {
                throw new Error('Document generation timed out. Check the DGP record.');
            }
            this.pollTimer = setTimeout(() => { this.pollTimer = undefined; this.checkStatus(); }, POLL_INTERVAL_MS);
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        }
    }

    async loadPreview() {
        this.loadingMessage = 'Loading document preview...';
        const url = await getPreviewUrl({ recordId: this.recordId, dgpId: this.dgpId });
        if (!this.isConnected) return;
        if (!url) throw new Error('The PDF preview URL was not returned.');
        this.pdfUrl = url;
        this.hasPreview = true;
        this.isLoading = false;
        this.clearTimer();
    }

    async handleSend() {
        this.isLoading = true;
        try {
            await sendToCustomer({
                recordId: this.recordId,
                configKey: this.isCompany ? 'Referral_Agreement_Company' : 'Referral_Agreement_Individual',
                dgpId: this.dgpId
            });
            this.dispatchEvent(new ShowToastEvent({ title: 'Success', message: 'Send request completed.', variant: 'success' }));
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        } finally {
            if (this.isConnected) this.isLoading = false;
        }
        await this.handleCancel();
    }

    // Create Contract: the previewed document becomes the partner's Contract (or the next draft of their contract that
    // was not signed), which goes to the CP Manager and the Head of Sales for verification
    async handleCreateContract() {
        this.isLoading = true;
        this.loadingMessage = 'Saving the contract...';
        try {
             if (this.uploadedDgpId !== this.dgpId) {
                await uploadReferralAgreement({
                    accountId: this.recordId,
                    dgpId: this.dgpId,
                    configKey: this.isCompany ? 'Referral_Agreement_Company' : 'Referral_Agreement_Individual'
                });
                this.uploadedDgpId = this.dgpId; // a retry does not upload twice
            }
            const result = await saveReferralContract({
                accountId: this.recordId,
                projectId: this.projectId,
                dgpId: this.dgpId
            });
            if (!this.isConnected) return;
            this.dispatchEvent(new ShowToastEvent({ title: 'Contract saved', message: result.message, variant: 'success' }));
            this.dispatchEvent(new RefreshEvent());
            this.dgpId = undefined;
            await this.handleCancel();
        } catch (error) {
            if (this.isConnected) {
                // The preview stays: only the save failed
                this.isLoading = false;
                this.dispatchEvent(new ShowToastEvent({
                    title: 'Contract not saved', message: this.getErrorMessage(error), variant: 'error', mode: 'sticky'
                }));
            }
        }
    }

    async handleCancel() {
        this.clearTimer();
        const dgpId = this.dgpId;
        this.dgpId = undefined;
        await this.removeGeneratedFiles(dgpId);
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    async removeGeneratedFiles(dgpId) {
        if (!dgpId || !this.recordId) return;
        try {
            await deleteGeneratedFiles({ recordId: this.recordId, dgpId });
        } catch (error) {
            this.clearTimer();
        }
    }

    clearTimer() {
        if (this.pollTimer) { clearTimeout(this.pollTimer); this.pollTimer = undefined; }
    }

    showError(message) {
        this.clearTimer();
        this.isLoading = false;
        this.errorMessage = message;
        this.dispatchEvent(new ShowToastEvent({ title: 'Document Generation Error', message, variant: 'error', mode: 'sticky' }));
    }

    getErrorMessage(error) {
        return error?.body?.message || error?.message || 'An unexpected error occurred.';
    }
}