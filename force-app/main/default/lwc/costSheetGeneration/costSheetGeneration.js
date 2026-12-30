import { LightningElement, api, track } from 'lwc';
import getOnLoadData from '@salesforce/apex/CostSheetGenerationController.getOnLoadData';
import getPricing from '@salesforce/apex/CostSheetGenerationController.getPricing';
import getSpecialDiscount from '@salesforce/apex/CostSheetGenerationController.getSpecialDiscount';
import getSchemeInstallments from '@salesforce/apex/CostSheetGenerationController.getSchemeInstallments';
import saveSpecialPlan from '@salesforce/apex/CostSheetGenerationController.saveSpecialPlan';
import saveCostSheet from '@salesforce/apex/CostSheetGenerationController.saveCostSheet';
import submitCostSheetForApproval from '@salesforce/apex/CostSheetGenerationController.submitCostSheetForApproval';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import modal from '@salesforce/resourceUrl/QuickActionCSS';
import { loadStyle } from 'lightning/platformResourceLoader';

const MONEY = new Intl.NumberFormat('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const money = (value) => MONEY.format(Number(value) || 0);
const round2 = (value) => Math.round((Number(value) || 0) * 100) / 100;

/**
 * Generate Cost Sheet: unit -> payment plan (a project scheme, or a special plan built here) ->
 * optional extra car parks -> the lines priced from SAP's Pricing Master and Tax Master -> discount
 * -> save. The server prices the selection again on save; the numbers here are for the advisor.
 */
export default class CostSheetGeneration extends LightningElement {
    _recordId;
    opp;
    units = [];
    schemes = [];
    parkings = [];
    defaultParkings = [];
    milestones = [];
    discountAvailable = false;
    loadError;
    emailError;
    /** Why the selection cannot be priced (e.g. tax not set up in SAP); stays on screen until the selection changes. */
    pricingError;
    isLoading = false;
    isSaving = false;
    step = 'select';

    selectedUnitId;
    selectedSchemeId;
    selectedParkingIds = [];

    showBuilder = false;
    planName = '';
    @track planRows = [];
    rowKey = 0;

    pricing;
    warnings = [];
    specialDiscount;
    discountApplicable = 'No';
    discountAmount = 0;
    discountPercent = 0;
    /** SW 08: the version the cost sheet being made will be, and why it is being re-quoted (version 2 on). */
    nextVersion = 1;
    revisionReason = '';

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value) {
            this.load();
        }
    }

    connectedCallback() {
        loadStyle(this, modal);
    }

    load(keepSchemeId) {
        this.isLoading = true;
        return getOnLoadData({ recordId: this._recordId })
            .then((data) => {
                this.opp = data.opp;
                this.units = data.unitList || [];
                this.schemes = data.schemeList || [];
                this.parkings = data.parkingList || [];
                this.defaultParkings = data.defaultParkingList || [];
                this.milestones = data.milestoneList || [];
                this.discountAvailable = data.discountAvailable === true;
                this.nextVersion = data.nextVersion || 1;
                this.loadError = data.errorMessage;
                this.emailError = data.emailError;
                if (!this.selectedUnitId && this.opp && this.opp.Unit__c && this.units.some((u) => u.Id === this.opp.Unit__c)) {
                    this.selectedUnitId = this.opp.Unit__c;
                }
                if (keepSchemeId) {
                    this.selectedSchemeId = keepSchemeId;
                    this.pricingError = null;
                }
            })
            .catch((error) => {
                this.loadError = this.errorText(error, 'The cost sheet data could not be loaded.');
            })
            .finally(() => {
                this.isLoading = false;
            });
    }

    // ---------- step 1 ----------
    get stepSubtitle() {
        return this.step === 'price' ? 'Review the price, discount and taxes' : 'Select the unit, payment plan and car parks (SW 08)';
    }
    get showSelectStep() {
        return this.step === 'select' && !this.loadError && this.opp;
    }
    get showPriceStep() {
        return this.step === 'price';
    }
    get noUnit() {
        return !this.selectedUnitId;
    }
    get unitOptions() {
        return this.units.map((u) => ({
            // The list is the available units plus the booking's own one (CostSheetGenerationController).
            label: (u.Unit_Name_Code__c || u.Name) + (this.opp && u.Id === this.opp.Unit__c ? ' (this booking)' : ''),
            value: u.Id
        }));
    }
    get selectedUnit() {
        return this.units.find((u) => u.Id === this.selectedUnitId);
    }
    get selectedUnitLabel() {
        const u = this.selectedUnit;
        return u ? u.Unit_Name_Code__c || u.Name : '';
    }
    get unitBlockId() {
        const u = this.selectedUnit;
        if (!u) {
            return null;
        }
        return u.Floor__r ? u.Floor__r.Block__c : null;
    }
    get applicableSchemes() {
        const blockId = this.unitBlockId;
        return this.schemes.filter((s) => !s.Block__c || s.Block__c === blockId);
    }
    get schemeOptions() {
        return this.applicableSchemes.map((s) => ({
            label: s.Name + ' (' + (s.IsStandard__c ? 'Standard' : 'Special') + (s.Opportunity__c ? ', this booking' : '') + ')',
            value: s.Id
        }));
    }
    get schemePlaceholder() {
        if (this.noUnit) {
            return 'Select a unit first';
        }
        return this.applicableSchemes.length ? 'Select a payment plan' : 'No plan for this unit\'s block: build a special plan';
    }
    get selectedScheme() {
        return this.schemes.find((s) => s.Id === this.selectedSchemeId);
    }
    get selectedSchemeLabel() {
        return this.selectedScheme ? this.selectedScheme.Name : '';
    }
    get selectedSchemeHint() {
        const s = this.selectedScheme;
        if (!s) {
            return null;
        }
        const count = s.Payment_Scheme_Installments__r ? s.Payment_Scheme_Installments__r.length : 0;
        return count + ' installments. ' + (s.IsStandard__c
            ? 'Standard plan: installments are demanded when SAP completes their milestones, and due after the demand window.'
            : 'Special plan: has its own demand dates; collected into a virtual account, never escrow.');
    }
    get parkingOptions() {
        return this.parkings.map((p) => ({
            label: (p.Material_Code__c || p.Name) + (p.Parking_Type__c ? ' - ' + p.Parking_Type__c : ''),
            value: p.Id
        }));
    }
    get hasParkings() {
        return this.parkings.length > 0;
    }
    /** Car parks that come with the selected unit; the pricing adds them on its own. */
    get unitDefaultParkings() {
        return this.defaultParkings.filter((p) => p.Unit__c === this.selectedUnitId);
    }
    get hasDefaultParkings() {
        return this.unitDefaultParkings.length > 0;
    }
    get defaultParkingLabel() {
        return this.unitDefaultParkings
            .map((p) => (p.Material_Code__c || p.Name) + (p.Parking_Type__c ? ' (' + p.Parking_Type__c + ')' : ''))
            .join(', ');
    }
    get isNextDisabled() {
        return !this.selectedUnitId || !this.selectedSchemeId || this.isLoading || this.showBuilder || !!this.pricingError;
    }

    handleUnitChange(event) {
        this.selectedUnitId = event.detail.value;
        this.pricingError = null;
        if (this.selectedSchemeId && !this.applicableSchemes.some((s) => s.Id === this.selectedSchemeId)) {
            this.selectedSchemeId = null;
        }
    }
    handleSchemeChange(event) {
        this.selectedSchemeId = event.detail.value;
        this.pricingError = null;
    }
    handleParkingChange(event) {
        this.selectedParkingIds = event.detail.value;
        this.pricingError = null;
    }

    // ---------- special plan builder ----------
    get milestoneOptions() {
        return this.milestones.map((m) => ({
            label: m.Name + (m.SAP_Milestone_No__c ? ' [' + m.SAP_Milestone_No__c + ']' : '')
                + (m.Completion_Date__c ? ' - completed ' + m.Completion_Date__c : ''),
            value: m.Id
        }));
    }
    get planTotal() {
        return round2(this.planRows.reduce((sum, r) => sum + (Number(r.percent) || 0), 0));
    }
    get planTypeLabel() {
        return this.planRows.some((r) => r.dueDate)
            ? 'Special plan (has demand dates)'
            : 'No demand dates: installments follow the SAP milestones';
    }

    openBuilder() {
        this.planName = 'Special Plan - ' + (this.opp ? this.opp.Name : '');
        this.showBuilder = true;
        if (!this.selectedSchemeId) {
            this.planRows = this.renumber([this.newRow({})]);
            return;
        }
        // Start from the selected plan's installments.
        getSchemeInstallments({ paymentSchemeId: this.selectedSchemeId })
            .then((rows) => {
                this.planRows = this.renumber(rows.length
                    ? rows.map((r) => this.newRow({
                        milestoneId: r.Payment_Schedule_Master__c,
                        percent: r.Installment__c,
                        displayOrder: r.Display_Order__c,
                        dueDate: r.Milestone_Completion_Date__c
                    }))
                    : [this.newRow({})]);
            })
            .catch((error) => this.toast('Error', this.errorText(error, 'The plan could not be read.'), 'error'));
    }
    closeBuilder() {
        this.showBuilder = false;
        this.planRows = [];
    }
    newRow(values) {
        this.rowKey += 1;
        return {
            key: 'r' + this.rowKey,
            milestoneId: values.milestoneId || null,
            percent: values.percent != null ? values.percent : null,
            displayOrder: values.displayOrder != null ? values.displayOrder : this.planRows.length + 1,
            dueDate: values.dueDate || null
        };
    }
    renumber(rows) {
        return rows.map((r, i) => ({ ...r, number: i + 1 }));
    }
    addRow() {
        this.planRows = this.renumber([...this.planRows, this.newRow({})]);
    }
    removeRow(event) {
        const key = event.currentTarget.dataset.key;
        this.planRows = this.renumber(this.planRows.filter((r) => r.key !== key));
    }
    handleRowChange(event) {
        const key = event.target.dataset.key;
        const field = event.target.dataset.field;
        const value = event.detail.value;
        this.planRows = this.renumber(this.planRows.map((r) => (r.key === key ? { ...r, [field]: value || null } : r)));
    }
    handlePlanName(event) {
        this.planName = event.detail.value;
    }
    savePlan() {
        this.isSaving = true;
        const rows = this.planRows.map((r) => ({
            milestoneId: r.milestoneId,
            percent: r.percent != null ? Number(r.percent) : null,
            displayOrder: r.displayOrder != null ? Number(r.displayOrder) : null,
            dueDate: r.dueDate || null
        }));
        saveSpecialPlan({
            opportunityId: this.opp.Id,
            unitId: this.selectedUnitId,
            name: this.planName,
            rowsJson: JSON.stringify(rows),
            baseSchemeId: this.selectedSchemeId || null
        })
            .then((schemeId) => {
                this.closeBuilder();
                this.toast('Success', 'Payment plan saved for this booking.', 'success');
                return this.load(schemeId);
            })
            .catch((error) => this.toast('Error', this.errorText(error, 'The plan could not be saved.'), 'error'))
            .finally(() => {
                this.isSaving = false;
            });
    }

    // ---------- step 2 ----------
    handleNext() {
        this.isLoading = true;
        this.pricingError = null;
        getPricing({ opportunityId: this.opp.Id, unitId: this.selectedUnitId, parkingIds: this.selectedParkingIds })
            .then((result) => {
                this.pricing = result;
                this.warnings = result.warnings || [];
                this.discountApplicable = 'No';
                this.discountAmount = 0;
                this.discountPercent = 0;
                this.step = 'price';
                return getSpecialDiscount({ unitId: this.selectedUnitId });
            })
            .then((special) => {
                this.specialDiscount = special;
                if (special) {
                    // The unit's approved Special Discount is its only discount (no On Spot discount on top)
                    this.discountApplicable = 'Yes';
                    if (special.Discount_Type__c === 'Slash price') {
                        const amount = Math.min(Number(special.Slash_Price__c) || 0, this.unitNet);
                        this.discountAmount = round2(amount);
                        this.discountPercent = this.unitNet ? round2(amount / this.unitNet * 100) : 0;
                    } else {
                        this.setDiscountPercent(Number(special.Discount_Percentage__c) || 0);
                    }
                }
            })
            .catch((error) => {
                // Kept on the screen, not a toast: the selection cannot go further until it is fixed
                // (for a tax that is not set up, in SAP) or another unit / car park is chosen.
                this.pricingError = this.errorText(error, 'The unit could not be priced.');
            })
            .finally(() => {
                this.isLoading = false;
            });
    }
    handleBack() {
        this.step = 'select';
    }

    get hasWarnings() {
        return this.warnings.length > 0;
    }
    get currencyCode() {
        return this.pricing ? this.pricing.currencyCode : '';
    }
    get displayLines() {
        const lines = this.pricing ? this.pricing.lines : [];
        return lines.map((l, i) => ({
            key: 'l' + i,
            name: l.Line_Name__c,
            condition: l.Condition_Type__c,
            statistical: l.Statistical__c,
            rowClass: l.Statistical__c ? 'slds-text-color_weak' : '',
            amount: money(l.Amount__c),
            taxPercent: l.Statistical__c ? '' : (Number(l.Tax_Percentage__c) || 0) + '%',
            tax: l.Statistical__c ? '' : money(l.Tax_Amount__c),
            total: l.Statistical__c ? '' : money((Number(l.Amount__c) || 0) + (Number(l.Tax_Amount__c) || 0))
        }));
    }
    /** The unit's price: the base the advisor's discount applies to. */
    get unitNet() {
        const lines = this.pricing ? this.pricing.lines : [];
        return round2(lines
            .filter((l) => l.Material_Unit__c && !l.Statistical__c)
            .reduce((sum, l) => sum + (Number(l.Amount__c) || 0), 0));
    }
    get specialDiscountName() {
        return this.specialDiscount ? this.specialDiscount.Special_Discount_Name__c || this.specialDiscount.Name : '';
    }
    get specialDiscountPercent() {
        return this.specialDiscount ? this.specialDiscount.Discount_Percentage__c : 0;
    }
    /** "10%" or "Slash price 50,000.00", as the special discount is set up. */
    get specialDiscountLabel() {
        if (!this.specialDiscount) {
            return '';
        }
        return this.specialDiscount.Discount_Type__c === 'Slash price'
            ? 'Slash price ' + money(this.specialDiscount.Slash_Price__c)
            : (this.specialDiscount.Discount_Percentage__c || 0) + '%';
    }
    get isRevision() {
        return this.nextVersion > 1;
    }
    get versionLabel() {
        return 'Version ' + this.nextVersion + ' of this booking\'s quote';
    }
    handleRevisionReason(event) {
        this.revisionReason = event.target.value;
    }
    get showDiscountChoice() {
        return this.discountAvailable && !this.specialDiscount;
    }
    get discountOptions() {
        return [
            { label: 'Yes', value: 'Yes' },
            { label: 'No', value: 'No' }
        ];
    }
    get isDiscountApplicable() {
        return this.discountApplicable === 'Yes';
    }
    get effectiveDiscount() {
        return this.isDiscountApplicable ? round2(this.discountAmount) : 0;
    }
    get hasDiscount() {
        return this.effectiveDiscount > 0;
    }
    get discountTax() {
        const pct = this.pricing ? Number(this.pricing.unitTaxPercentage) || 0 : 0;
        return round2(this.effectiveDiscount * pct / 100);
    }
    get formattedNet() {
        return money(this.pricing ? this.pricing.netExcludingTax : 0);
    }
    get formattedDiscount() {
        return money(this.effectiveDiscount);
    }
    get formattedTax() {
        return money((this.pricing ? Number(this.pricing.tax) || 0 : 0) - this.discountTax);
    }
    get formattedTotal() {
        const net = this.pricing ? Number(this.pricing.netExcludingTax) || 0 : 0;
        const tax = this.pricing ? Number(this.pricing.tax) || 0 : 0;
        return money(net - this.effectiveDiscount + tax - this.discountTax);
    }

    handleDiscountApplicable(event) {
        this.discountApplicable = event.detail.value;
        if (this.discountApplicable === 'No') {
            this.discountAmount = 0;
            this.discountPercent = 0;
        }
    }
    handleDiscountAmountChange(event) {
        let amount = Number(event.target.value);
        if (!amount || amount < 0) {
            amount = 0;
        }
        if (amount > this.unitNet) {
            this.toast('Error', 'The discount cannot be more than the unit price (' + money(this.unitNet) + ').', 'error');
            amount = this.unitNet;
        }
        this.discountAmount = round2(amount);
        this.discountPercent = this.unitNet ? round2(amount / this.unitNet * 100) : 0;
    }
    handleDiscountPercentChange(event) {
        let pct = Number(event.target.value);
        if (!pct || pct < 0) {
            pct = 0;
        }
        if (pct > 100) {
            pct = 100;
        }
        this.setDiscountPercent(pct);
    }
    setDiscountPercent(pct) {
        this.discountPercent = round2(pct);
        this.discountAmount = round2(this.unitNet * pct / 100);
    }

    handleSave() {
        if (this.isRevision && !(this.revisionReason || '').trim()) {
            this.toast('Error', 'Enter the reason for this revision of the quote.', 'error');
            return;
        }
        this.isSaving = true;
        saveCostSheet({
            opportunityId: this.opp.Id,
            unitId: this.selectedUnitId,
            paymentSchemeId: this.selectedSchemeId,
            parkingIds: this.selectedParkingIds,
            discountAmount: this.effectiveDiscount,
            discountPercent: this.isDiscountApplicable ? Number(this.discountPercent) || 0 : 0,
            revisionReason: this.isRevision ? this.revisionReason : null
        })
            .then((costSheetId) =>
                // Success is shown only once the approval submission went through. If it fails the
                // cost sheet is already saved, so the screen still closes (saving again would create
                // a second sheet) and the error says what to do.
                submitCostSheetForApproval({ data: null, costSheetId })
                    .then((submitted) => this.toast('Success', submitted
                        ? 'Cost Sheet saved and its discount submitted for approval.'
                        : 'Cost Sheet saved.', 'success'))
                    .catch((approvalError) => this.toast('Error',
                        'The Cost Sheet was saved, but submitting it for approval failed: '
                        + this.errorText(approvalError, 'unknown error')
                        + '. Please contact your administrator before generating another Cost Sheet.', 'error'))
                    .finally(() => this.close()),
            (error) => this.toast('Error', this.errorText(error, 'Error while saving Cost Sheet.'), 'error'))
            .finally(() => {
                this.isSaving = false;
            });
    }

    // ---------- helpers ----------
    errorText(error, fallback) {
        return (error && error.body && error.body.message) || (error && error.message) || fallback;
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    close() {
        this.dispatchEvent(new CloseActionScreenEvent());
        this.dispatchEvent(new CustomEvent('cancel'));
        this.dispatchEvent(new CustomEvent('close'));
    }
}