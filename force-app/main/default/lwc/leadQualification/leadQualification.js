import { LightningElement, api, wire, track } from 'lwc';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import qualifyLead from '@salesforce/apex/LeadLogicController.qualifyLead';
import LEAD_STATUS_FIELD from '@salesforce/schema/Lead.Status';
import LEAD_NAME_FIELD from '@salesforce/schema/Lead.Name';
import LEAD_COMPANY_FIELD from '@salesforce/schema/Lead.Company';
import PURCHASE_PURPOSE_FIELD from '@salesforce/schema/Lead.Purchase_Purpose__c';
import UNIT_TYPE_FIELD from '@salesforce/schema/Lead.Unit_Type__c';
import UNIT_SIZE_FIELD from '@salesforce/schema/Lead.Unit_Size__c';
import PURCHASE_TIMELINE_FIELD from '@salesforce/schema/Lead.Purchase_Timeline__c';
import ASSESS_BUDGET_FIELD from '@salesforce/schema/Lead.Assess_Budget__c';
import ASSESS_FINANCE_READINESS_FIELD from '@salesforce/schema/Lead.Assess_Finance_Readiness__c';

const FIELDS = [ LEAD_STATUS_FIELD, LEAD_NAME_FIELD, LEAD_COMPANY_FIELD,  PURCHASE_PURPOSE_FIELD,
    UNIT_TYPE_FIELD,UNIT_SIZE_FIELD,   PURCHASE_TIMELINE_FIELD,  ASSESS_BUDGET_FIELD, ASSESS_FINANCE_READINESS_FIELD];

export default class LeadQualification extends LightningElement {
    @api recordId;

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    lead;

    @track qualificationStatus = '';
    @track reason = '';
    @track selectedReasonTags = [];
    @track isSaving = false;
    @track showStatusError = false;
    @track showReasonError = false;


    qualificationOptions = [
        {
            label: 'Qualified',
            value: 'Qualified',
            iconName: 'utility:check',
            badgeText: 'Verified Lead',
            badgeClass: 'decision-badge decision-badge--qualified',
            description: 'Lead meets investment criteria and is verified for sales follow-up.',
            labelClass: 'decision-card decision-card--qualified'
        },
        {
            label: 'Not Qualified',
            value: 'Not Qualified',
            iconName: 'utility:close',
            badgeText: 'Disqualified',
            badgeClass: 'decision-badge decision-badge--not-qualified',
            description: 'Lead does not meet requirements or has declined interest.',
            labelClass: 'decision-card decision-card--not-qualified'
        }
    ];

    qualifiedReasonTags = [
        'Budget Confirmed',
        'Site Visit Requested',
        'High Purchase Intent',
        'Decision Maker Engaged',
        'Immediate Requirement'
    ];

    notQualifiedReasonTags = [
        'Budget Mismatch',
        'Location Preference',
        'Invalid Contact Details',
        'Purchased Elsewhere',
        'No Longer Interested',
        'Looking for Rental'
    ];
    get purchasePurpose() {
        return getFieldValue(this.lead?.data, PURCHASE_PURPOSE_FIELD) || '--';
    }

    get unitType() {
        return getFieldValue(this.lead?.data, UNIT_TYPE_FIELD) || '--';
    }

    get unitSqft() {
        const value = getFieldValue(this.lead?.data, UNIT_SIZE_FIELD);
        return value !== null && value !== undefined
            ? Number(value).toLocaleString('en-US')
            : '--';
    }

    get purchaseTimeline() {
        return getFieldValue(this.lead?.data, PURCHASE_TIMELINE_FIELD) || '--';
    }

    get assessBudget() {
        return getFieldValue(this.lead?.data, ASSESS_BUDGET_FIELD) || '--';
    }

    get assessFinanceReadiness() {
        return getFieldValue(this.lead?.data, ASSESS_FINANCE_READINESS_FIELD) || '--';
    }

    get currentStatus() {
        return getFieldValue(this.lead?.data, LEAD_STATUS_FIELD) || '';
    }

    get leadName() {
        return getFieldValue(this.lead?.data, LEAD_NAME_FIELD) || 'Lead Record';
    }

    get leadCompany() {
        return getFieldValue(this.lead?.data, LEAD_COMPANY_FIELD) || '';
    }

    get isNotContacted() {
        if (!this.lead?.data) {
            return false;
        }
        return this.currentStatus !== 'Contacted';
    }

    get isSaveDisabled() {
        return this.isSaving || this.isNotContacted;
    }

    get saveLabel() {
        return this.isSaving ? 'Submitting...' : 'Confirm Decision';
    }

    get isQualified() {
        return this.qualificationStatus === 'Qualified';
    }

    get isNotQualified() {
        return this.qualificationStatus === 'Not Qualified';
    }

    get activeReasonTags() {
        const tags = this.isQualified
            ? this.qualifiedReasonTags
            : this.isNotQualified
                ? this.notQualifiedReasonTags
                : [];

        return tags.map(tag => ({
            label: tag,
            selected: this.selectedReasonTags.includes(tag),
            buttonClass: this.selectedReasonTags.includes(tag)
                ? 'chip-button chip-button--selected'
                : 'chip-button'
        }));
    }

    get reasonLength() {
        return this.reason ? this.reason.length : 0;
    }

    get reasonClass() {
        const base = 'reason-textarea';
        return this.showReasonError ? `${base} textarea-error` : base;
    }

    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    handleStatusChange(event) {
        this.qualificationStatus = event.target.value;
        this.selectedReasonTags = [];
        this.reason = '';
        this.showStatusError = false;
        this.showReasonError = false;
    }

    handleReasonChange(event) {
        this.reason = event.target.value;
        if (this.reason && this.reason.trim()) {
            this.showReasonError = false;
        }
    }

    handleTagClick(event) {
        if (this.isNotContacted) {
            return;
        }
        const tag = event.currentTarget.dataset.tag;
        if (!tag) {
            return;
        }

        const isSelected = this.selectedReasonTags.includes(tag);
        const nextSelectedTags = isSelected
            ? this.selectedReasonTags.filter(item => item !== tag)
            : [...this.selectedReasonTags, tag];

        this.selectedReasonTags = nextSelectedTags;
        this.reason = nextSelectedTags.length ? nextSelectedTags.join(', ') : '';
        this.showReasonError = false;
    }

    async handleSave() {
        let isValid = true;

        if (!this.qualificationStatus) {
            this.showStatusError = true;
            isValid = false;
        }

        if (!this.reason || !this.reason.trim()) {
            this.showReasonError = true;
            isValid = false;
        }

        if (!isValid) {
            return;
        }

        this.isSaving = true;

        try {
            await qualifyLead({
                leadId: this.recordId,
                status: this.qualificationStatus,
                reason: this.reason.trim()
            });

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Decision Recorded',
                    message: `Lead has been marked as "${this.qualificationStatus}" successfully.`,
                    variant: 'success'
                })
            );

            // Close the quick action modal
            this.dispatchEvent(new CloseActionScreenEvent());

            // Refresh the record data across the page
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        } catch (error) {
            const msg =
                error?.body?.message ||
                error?.message ||
                'An unexpected error occurred while updating the lead.';

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Error',
                    message: msg,
                    variant: 'error',
                    mode: 'sticky'
                })
            );
        } finally {
            this.isSaving = false;
        }
    }
}