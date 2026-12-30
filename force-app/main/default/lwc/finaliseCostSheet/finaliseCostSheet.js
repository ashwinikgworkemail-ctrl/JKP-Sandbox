import { LightningElement, api, track } from 'lwc';
import { loadStyle } from "lightning/platformResourceLoader";
import modal from "@salesforce/resourceUrl/custommodalcss";
import getRecordDetails from '@salesforce/apex/FinaliseCostSheetController.getRecordDetails';
import { CloseActionScreenEvent } from 'lightning/modal';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import finalise from '@salesforce/apex/FinaliseCostSheetController.finalise';
import checkStandardPaymentScheme from '@salesforce/apex/FinaliseCostSheetController.checkStandardPaymentScheme';
import getCostSheetPreview from '@salesforce/apex/FinaliseCostSheetController.getCostSheetPreview';
import generatePaymentSchedulePreview from '@salesforce/apex/FinaliseCostSheetController.generatePaymentSchedulePreview';
import getCustomizations from '@salesforce/apex/FinaliseCostSheetController.getCustomizations';
import { formatNumber } from 'c/commissionUtils';

// Amounts on screen: 4050000 -> '4,050,000.00'. Display only; the totals add up the raw numbers.
const money = (value) => formatNumber(value || 0, 2);

export default class FinaliseCostSheet extends LightningElement {

    @api recordId;
    @track costSheetRecords = [];
    @track error;
    selectedCostSheetId = null;
    @track paymentSchedules = [];
    customizations = [];
    @track showButton = false;
    @track payment = false;
    @track firstScreen = true;
    @track approval = false;
    @track isDisabledNext = false;

    @track installment = 0;
    @track aggrementValue = 0;
    @track taxAmount = 0;
    @track otherCharges = 0;

    @track otherTaxAmount = 0;
    @track isDisabledApproval = false;


    @track priceElementMasterinstallment = 0;
    @track priceElementMasterDiscount = 0;
    @track priceElementMasterActualDiscount = 0;
    @track priceElementMasterActualDiscountWithoutTax = 0;
    @track priceElementMasterTaxAmount = 0;
    @track priceElementMasterQuantity = 0;
    @track priceElementMasterRate = 0;

    @track showHoldConfirmation = false;
    @track showEscrowConfirmation = false;
    @track selectedEscrowOption = null;

    escrowOptions = [
        {
            label: 'With Escrow Account',
            value: 'WITH'
        },
        {
            label: 'Without Escrow Account',
            value: 'WITHOUT'
        }
    ];
    // ---- steps of the screen (one frame, c/jkpActionShell) ----
    get isSelectStep() {
        return this.firstScreen && !this.showHoldConfirmation && !this.showEscrowConfirmation;
    }
    get isReviewStep() {
        return this.payment && this.approval && !this.showHoldConfirmation && !this.showEscrowConfirmation;
    }
    get stepSubtitle() {
        if (this.showEscrowConfirmation) return 'With or without escrow (SW 10.8)';
        if (this.showHoldConfirmation) return 'Confirm and finalise';
        if (this.isReviewStep) return 'Review the payment schedule and the pricing';
        return 'Select the cost sheet (SW 10)';
    }
    get noCostSheets() {
        return !this.costSheetRecords || this.costSheetRecords.length === 0;
    }
    get nextDisabled() {
        return !this.selectedCostSheetId || this.isDisabledNext;
    }
    get isBusy() {
        return this.isDisabledNext || this.isDisabledApproval;
    }
    get errorText() {
        return this.errorMessage(this.error, 'Something went wrong.');
    }

    get isEscrowConfirmDisabled() {
        return !this.selectedEscrowOption || this.isDisabledApproval;
    }

    // The cost sheet the user is finalising: the one picked on the first screen, or, when the
    // Opportunity already has a finalised sheet, that one. Never simply the first in the list.
    get targetCostSheetId() {
        if (this.selectedCostSheetId) {
            return this.selectedCostSheetId;
        }
        const finalised = (this.costSheetRecords || []).find(cs => cs.finalize_CostSheet__c);
        return finalised ? finalised.Id : null;
    }

    noCostSheetSelected() {
        this.showToast('Error', 'Please select a Cost Sheet first.', 'error');
    }


    connectedCallback() {
        debugger;
        loadStyle(this, modal);
        console.log('this.recordId==>' + this.recordId);
        if (this.recordId) {
            this.sendRecordIdToApex();
        }
    }

    sendRecordIdToApex() {
        debugger;
        getRecordDetails({ recordId: this.recordId })
            .then(result => {
                this.costSheetRecords = result.costSheetRecords;
                this.costPricingAsstnList = result.costPricingAsstnList;

                this.costSheetRecords = this.costSheetRecords.map(costSheet => {
                    return {
                        ...costSheet,
                        isSelected: costSheet.finalize_CostSheet__c, // Mark as selected if finalized
                        planName: costSheet.Payment_Scheme__r ? costSheet.Payment_Scheme__r.Name : '',
                        planType: costSheet.Payment_Scheme__r ? (costSheet.Payment_Scheme__r.IsStandard__c ? 'Standard' : 'Special') : '',
                        trimmedCreatedDate: costSheet.CreatedDate ? costSheet.CreatedDate.split('T')[0] : null // Trim time from CreatedDate
                    };
                });
                console.log('costSheetRecords ---> '+this.costSheetRecords);
                if (this.costSheetRecords.some(cs => cs.finalize_CostSheet__c == true)) {
                    this.approval = true;
                }


                this.paymentSchedules = result.paymentScheduleRecords;
                if (this.paymentSchedules && this.paymentSchedules.length > 0) {
                    this.showButton = false;
                    this.payment = true;
                    console.log('Payment schedules found:', this.paymentSchedules);

                    this.paymentSchedules = this.paymentSchedules.map((schedule, index) => {
                        // Accumulate the totals
                        this.installment += schedule.Installment__c || 0;
                        this.aggrementValue += schedule.Agreement_Value__c || 0;
                        this.taxAmount += schedule.Tax_Amount__c || 0;
                        this.otherCharges += schedule.Other_Charges__c || 0;
                        this.otherTaxAmount += schedule.Other_Tax_Amount__c || 0;

                        // Add serial number
                        return {
                            ...schedule,
                            serialNumber: index + 1, // Adding serial number starting from 1
                            Agreement_Value__c: money(schedule.Agreement_Value__c),
                            Tax_Amount__c: money(schedule.Tax_Amount__c),
                            Other_Charges__c: money(schedule.Other_Charges__c),
                            Other_Tax_Amount__c: money(schedule.Other_Tax_Amount__c)
                        };
                    });
                    // Format the totals after all rows are processed
                    //this.installment = this.installment.toFixed(2);
                    this.aggrementValue = this.aggrementValue.toFixed(2);
                    this.taxAmount = this.taxAmount.toFixed(2);
                    this.otherCharges = this.otherCharges.toFixed(2);
                    this.otherTaxAmount = this.otherTaxAmount.toFixed(2);
                }


                this.costPricingAsstnList = this.preparePricingLines(this.costPricingAsstnList);
                this.costPricingAsstnList.forEach((item) => this.addPricingTotals(item));
                this.error = undefined;
                console.log('this.paymentSchedules:', this.paymentSchedules);
            })
            .catch(error => {
                this.error = error;
            });
    }
    handleHoldCancel() {
        this.showHoldConfirmation = false;
        this.firstScreen = false;
        this.payment = true;
    }
    handleEscrowCancel() {
        this.showEscrowConfirmation = false;
        this.selectedEscrowOption = null;
        this.payment = true;
    }
    handleEscrowConfirm() {
        if (!this.selectedEscrowOption) {
            return;
        }
        this.showEscrowConfirmation = false;
        this.runFinalise(this.selectedEscrowOption);
    }
    handleFinalizeClick() {
        this.payment = false;
        this.firstScreen = false;
        this.showHoldConfirmation = true;
    }
    handleBack() {
        this.payment = false;
        this.firstScreen = true;
        this.approval = false;
    }
    handleEscrowOptionChange(event) {
        this.selectedEscrowOption = event.detail.value;
        console.log( 'Selected Escrow Option:',this.selectedEscrowOption );
    }
    /**
     * Nothing is saved until every answer is in: a standard plan is asked With or Without Escrow
     * first, then finalise() maps the account, holds the unit, creates the schedule and moves the
     * stage in one transaction (all or nothing).
     */
    handleHoldConfirm() {
        const costSheetId = this.targetCostSheetId;
        if (!costSheetId) {
            this.noCostSheetSelected();
            return;
        }
        checkStandardPaymentScheme({ costSheetId })
            .then(isStandard => {
                this.showHoldConfirmation = false;
                if (isStandard === true) {
                    this.payment = false;
                    this.firstScreen = false;
                    this.selectedEscrowOption = null;
                    this.showEscrowConfirmation = true;
                } else {
                    this.runFinalise(null);
                }
            })
            .catch(error => {
                this.error = error;
                this.showToast('Error', this.errorMessage(error, 'Unable to continue finalizing the Cost Sheet.'), 'error');
            });
    }

    runFinalise(escrowOption) {
        if (!this.targetCostSheetId) {
            this.noCostSheetSelected();
            return;
        }
        this.isDisabledApproval = true;
        finalise({ recordId: this.recordId, costSheetId: this.targetCostSheetId, escrowOption })
            .then(() => {
                this.showToast('Success', 'Cost sheet finalised and payment schedule created.', 'success');
                this.closeComponent();
            })
            .catch(error => {
                this.error = error;
                // Nothing was saved: the unit is still Available and the booking is unchanged.
                this.showToast('Error', this.errorMessage(error, 'Unable to finalise the Cost Sheet.'), 'error');
                this.firstScreen = false;
                this.payment = true;
            })
            .finally(() => {
                this.isDisabledApproval = false;
            });
    }

    errorMessage(error, fallback) {
        return error?.body?.message || error?.message || fallback;
    }

    handleRadioChange(event) {
        debugger;
        const selectedCostSheetId = event.target.value;
        console.log('Selected Cost Sheet Id:', selectedCostSheetId);

        this.costSheetRecords = this.costSheetRecords.map(costSheet => {
            return {
                ...costSheet,
                isSelected: costSheet.Id === selectedCostSheetId 
            };
        });

        // Store the selected cost sheet ID and show the Next button
        this.selectedCostSheetId = selectedCostSheetId;
        this.showButton = true; // Show the Next button once a checkbox is selected
    }
    
    handleNext() {
        debugger;
        if (!this.selectedCostSheetId) return;
    
        this.isDisabledNext = true;
    
        Promise.all([
            getCostSheetPreview({ costSheetId: this.selectedCostSheetId }),
            generatePaymentSchedulePreview({ costSheetId: this.selectedCostSheetId }),
            getCustomizations({ costSheetId: this.selectedCostSheetId })
        ])
        .then(([previewResult, schedulePreview, customizations]) => {
            this.customizations = (customizations || []).map((c) => ({
                id: c.Id,
                name: c.Name,
                amount: money(c.Amount__c),
                tax: money(c.Tax_Amount__c),
                total: money(c.Total_Amount__c),
                agreedDate: c.Agreed_Date__c,
                lateInterest: c.Apply_Late_Interest__c ? 'Yes' : 'No'
            }));
            this.costPricingAsstnList = previewResult.costPricingAsstnList || [];
            this.paymentSchedules = schedulePreview || [];
    
            this.resetTotals();
    
            this.paymentSchedules = this.paymentSchedules.map((schedule, index) => {
                this.installment += schedule.Installment__c || 0;
                this.aggrementValue += schedule.Agreement_Value__c || 0;
                this.taxAmount += schedule.Tax_Amount__c || 0;
                this.otherCharges += schedule.Other_Charges__c || 0;
                this.otherTaxAmount += schedule.Other_Tax_Amount__c || 0;
    
                return {
                    ...schedule,
                    serialNumber: index + 1,
                    Agreement_Value__c: money(Math.ceil(schedule.Agreement_Value__c || 0)),
                    Tax_Amount__c: money(Math.ceil(schedule.Tax_Amount__c || 0)),
                    Other_Charges__c: money(schedule.Other_Charges__c),
                    Other_Tax_Amount__c: money(schedule.Other_Tax_Amount__c)
                };
            });
    
            this.costPricingAsstnList = this.preparePricingLines(this.costPricingAsstnList);
            this.costPricingAsstnList.forEach((item) => this.addPricingTotals(item));
    
            this.aggrementValue = this.aggrementValue.toFixed(2);
            this.taxAmount = this.taxAmount.toFixed(2);
            this.otherCharges = this.otherCharges.toFixed(2);
            this.otherTaxAmount = this.otherTaxAmount.toFixed(2);
    
            this.showButton = false;
            this.payment = true;
            this.firstScreen = false;
            this.approval = true;
        })
        .catch(error => {
            console.error('Preview error:', error);
            this.showToast('Error', 'Unable to fetch preview data.', 'error');
        })
        .finally(() => {
            this.isDisabledNext = false;
        });
    }
    get hasCustomizations() {
        return this.customizations.length > 0;
    }
    resetTotals() {
        this.installment = 0;
        this.aggrementValue = 0;
        this.taxAmount = 0;
        this.otherCharges = 0;
        this.otherTaxAmount = 0;
    
        this.priceElementMasterinstallment = 0;
        this.priceElementMasterDiscount = 0;
        this.priceElementMasterActualDiscount = 0;
        this.priceElementMasterActualDiscountWithoutTax = 0;
        this.priceElementMasterTaxAmount = 0;
        this.priceElementMasterQuantity = 0;
        this.priceElementMasterRate = 0;
    }

    get roundedAgreementValue() {
        return Math.ceil(this.aggrementValue);
    }
    get roundedTaxAmount() {
        return Math.ceil(this.taxAmount);
    }

    /** The schedule and pricing totals as shown, with thousands separators. */
    get totalsDisplay() {
        return {
            agreementValue: money(this.roundedAgreementValue),
            taxAmount: money(this.roundedTaxAmount),
            otherCharges: money(this.otherCharges),
            otherTaxAmount: money(this.otherTaxAmount),
            pricingAmount: money(this.priceElementMasterinstallment),
            pricingDiscount: money(this.priceElementMasterDiscount),
            pricingWithoutTax: money(this.priceElementMasterActualDiscountWithoutTax),
            pricingTax: money(this.priceElementMasterTaxAmount),
            pricingActual: money(this.priceElementMasterActualDiscount)
        };
    }

    /** The pricing lines as shown; costPricingAsstnList keeps the numbers the totals add up. */
    get pricingRows() {
        return (this.costPricingAsstnList || []).map((line) => ({
            ...line,
            Rate__c: money(line.Rate__c),
            Amount__c: money(line.Amount__c),
            Discount_Amount__c: money(line.Discount_Amount__c),
            Total_Amount_Excluding_Tax__c: money(line.Total_Amount_Excluding_Tax__c),
            Tax_Amount__c: money(line.Tax_Amount__c),
            Actual_Amount__c: money(line.Actual_Amount__c)
        }));
    }
    

    @track costPricingAsstnList= [];
    /** Marks the statistical lines (ZJPL / ZJPQ): they go to SAP but are not part of the price. */
    preparePricingLines(lines) {
        return (lines || []).map((line) => ({
            ...line,
            Line_Name__c: line.Statistical__c ? line.Line_Name__c + ' (statistical, not in the price)' : line.Line_Name__c
        }));
    }

    /** Adds one pricing line to the table's totals; statistical lines stay out of them. */
    addPricingTotals(item) {
        if (!item || item.Statistical__c) {
            return;
        }
        this.priceElementMasterinstallment += item.Amount__c || 0;
        this.priceElementMasterDiscount += item.Discount_Amount__c || 0;
        this.priceElementMasterActualDiscount += item.Actual_Amount__c || 0;
        this.priceElementMasterActualDiscountWithoutTax += item.Total_Amount_Excluding_Tax__c || 0;
        this.priceElementMasterTaxAmount += item.Tax_Amount__c || 0;
        this.priceElementMasterQuantity += item.Quantity__c || 0;
        this.priceElementMasterRate += item.Rate__c || 0;
    }

    showToast(title, message, variant) {
        const event = new ShowToastEvent({
            title: title,
            message: message,
            variant: variant,
        });
        this.dispatchEvent(event);
    }

    closeComponent() {
        // Dispatch an event called "close"
        const closeEvent = new CustomEvent('close');
        this.dispatchEvent(closeEvent);
    }

}