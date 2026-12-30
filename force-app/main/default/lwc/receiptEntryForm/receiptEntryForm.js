import { LightningElement, api, wire } from 'lwc';
import { getRecord } from 'lightning/uiRecordApi';
import { getObjectInfo, getPicklistValues } from 'lightning/uiObjectInfoApi';
import USER_ID from '@salesforce/user/Id';
import RECEIPT_OBJECT from '@salesforce/schema/Receipt_Log__c';
import MODE_FIELD from '@salesforce/schema/Receipt_Log__c.Mode_of_Payment__c';

// A customer paying in is a Credit receipt; the advisor / CS form records only those.
const RECEIPT_TYPE = 'Credit';
// Payment methods paid by cheque: Cheque No. and Cheque Amount apply (DepositOverdueController.CHEQUE_MODES).
const CHEQUE_MODES = ['Cheque', 'Bank Draft'];
// Payment methods with no reference to quote.
const NO_REFERENCE_MODES = ['Cash'];
const NOT_SET = '—';

const BOOKING_FIELDS = [
    'Opportunity.CurrencyIsoCode',
    'Opportunity.Account.Name',
    'Opportunity.Project__r.Name',
    'Opportunity.Unit__r.Unit_Name_Code__c',
    'Opportunity.Unit__r.Material_Code__c',
    'Opportunity.Unit__r.Floor__r.Floor_Name__c',
    'Opportunity.Unit__r.Floor__r.Floor_No__c',
    'Opportunity.Unit__r.Floor__r.Block__r.Name'
];

/** Reads a field off a getRecord result, following relationship names; null when any step is empty. */
function valueAt(record, path) {
    let node = record;
    for (const name of path.split('.').slice(1)) {
        const field = node && node.fields && node.fields[name];
        if (!field || field.value === null || field.value === undefined) {
            return null;
        }
        node = field.value;
    }
    return node;
}

/**
 * The Investment Advisor / Customer Service Receipt Confirmation Form, laid out like Finance's sheet
 * and shared by every screen that records a customer payment on a booking (depositOverdue,
 * opportunityTaskAction). Project, unit, customer and advisor come from the booking and the user,
 * read-only; the advisor fills in the receipt, the payment reference, the date and the confirmation. The parent saves: it calls validate() and reads receipt.
 */
export default class ReceiptEntryForm extends LightningElement {
    /** The booking the receipt is for: its project, unit and customer fill sections A and B. */
    @api opportunityId;
    /** The amount to offer, e.g. the deposit or 1st tranche still outstanding. */
    @api
    get amount() {
        return this.amountValue;
    }
    set amount(value) {
        this.offeredAmount = value === null || value === undefined ? null : value;
        if (!this.amountTouched) {
            this.amountValue = this.offeredAmount;
        }
    }
    /** What the offered amount is, for the Remarks prompt, e.g. "deposit still outstanding". */
    @api dueLabel = 'amount due';

    booking;
    submitterName = NOT_SET;
    amountValue = null;
    offeredAmount = null;
    amountTouched = false;
    receiptDate = new Date().toISOString().slice(0, 10);
    paymentMode = null;
    chequeNo = null;
    transferReference = null;
    chequeAmountValue = null;
    chequeAmountTouched = false;
    bank = null;
    remarks = null;
    documentConfirmed = false;
    modeOptions = [];
    recordTypeId;

    @wire(getRecord, { recordId: '$opportunityId', optionalFields: BOOKING_FIELDS })
    wiredBooking({ data }) {
        if (data) {
            this.booking = data;
        }
    }

    @wire(getRecord, { recordId: USER_ID, fields: ['User.Name'] })
    wiredUser({ data }) {
        if (data) {
            this.submitterName = valueAt(data, 'User.Name') || NOT_SET;
        }
    }

    @wire(getObjectInfo, { objectApiName: RECEIPT_OBJECT })
    objectInfo({ data }) {
        if (data) {
            this.recordTypeId = data.defaultRecordTypeId;
        }
    }

    @wire(getPicklistValues, { recordTypeId: '$recordTypeId', fieldApiName: MODE_FIELD })
    modePicklist({ data }) {
        if (data) {
            this.modeOptions = data.values.map((v) => ({ label: v.label, value: v.value }));
        }
    }

    shown(path) {
        const value = this.booking ? valueAt(this.booking, path) : null;
        return value === null || value === '' ? NOT_SET : String(value);
    }
    get projectName() {
        return this.shown('Opportunity.Project__r.Name');
    }
    get towerBlock() {
        return this.shown('Opportunity.Unit__r.Floor__r.Block__r.Name');
    }
    get floor() {
        const name = this.shown('Opportunity.Unit__r.Floor__r.Floor_Name__c');
        return name !== NOT_SET ? name : this.shown('Opportunity.Unit__r.Floor__r.Floor_No__c');
    }
    get unitNo() {
        return this.shown('Opportunity.Unit__r.Unit_Name_Code__c');
    }
    get materialCode() {
        return this.shown('Opportunity.Unit__r.Material_Code__c');
    }
    get customerName() {
        return this.shown('Opportunity.Account.Name');
    }
    /** The receipt is saved in the booking's currency (LKR or USD). */
    get currencyCode() {
        return (this.booking && valueAt(this.booking, 'Opportunity.CurrencyIsoCode')) || 'LKR';
    }
    get amountLabel() {
        return `Receipt Amount (${this.currencyCode})`;
    }

    get isCheque() {
        return CHEQUE_MODES.includes(this.paymentMode);
    }
    get isTransfer() {
        return !!this.paymentMode && !this.isCheque && !NO_REFERENCE_MODES.includes(this.paymentMode);
    }
    /** Bank / Branch applies to any payment through a bank: everything except Cash. */
    get showBank() {
        return this.isCheque || this.isTransfer;
    }
    /** Section C shows only the rows for the chosen payment method; this fills it when there are none. */
    get referenceNote() {
        if (!this.paymentMode) {
            return 'Choose the Payment Method to enter its reference details.';
        }
        return this.showBank ? null : `No payment reference is needed for ${this.paymentMode}.`;
    }
    /** Remarks must say why when the amount is not the one offered (SW 12.7 for the deposit). */
    get remarksRequired() {
        return this.offeredAmount !== null && this.amountValue !== null && this.amountValue !== ''
            && Number(this.amountValue) !== Number(this.offeredAmount);
    }
    /** The cheque is in the booking's currency too. */
    get chequeAmountLabel() {
        return `Cheque Amount (${this.currencyCode})`;
    }
    /** The cheque is normally for the receipt amount, so that is offered until changed. */
    get chequeAmount() {
        return this.chequeAmountTouched ? this.chequeAmountValue : this.amountValue;
    }

    /** Shows the field errors; true when the receipt can be saved. */
    @api
    validate() {
        return [...this.template.querySelectorAll('lightning-input, lightning-combobox, lightning-textarea')]
            .reduce((ok, field) => field.reportValidity() && ok, true)
            && Number(this.amountValue) > 0;
    }

    /** The receipt as the Apex createReceipt / completeWithReceipt parameters name it. */
    @api
    get receipt() {
        const cheque = this.isCheque;
        return {
            amount: Number(this.amountValue),
            receiptType: RECEIPT_TYPE,
            receiptDate: this.receiptDate || null,
            paymentMode: this.paymentMode || null,
            // One reference is kept on the receipt: the Cheque No. or the Fund Transfer Reference.
            referenceNumber: (cheque ? this.chequeNo : this.isTransfer ? this.transferReference : null) || null,
            bank: this.showBank ? this.bank || null : null,
            remarks: this.remarks || null,
            chequeAmount: cheque && this.chequeAmount ? Number(this.chequeAmount) : null,
            documentConfirmed: this.documentConfirmed === true
        };
    }

    handleAmount(event) {
        this.amountTouched = true;
        this.amountValue = event.target.value;
    }
    handleDate(event) {
        this.receiptDate = event.target.value;
    }
    handleMode(event) {
        this.paymentMode = event.detail.value;
    }
    handleChequeNo(event) {
        this.chequeNo = event.target.value;
    }
    handleTransferReference(event) {
        this.transferReference = event.target.value;
    }
    handleChequeAmount(event) {
        this.chequeAmountTouched = true;
        this.chequeAmountValue = event.target.value;
    }
    handleBank(event) {
        this.bank = event.target.value;
    }
    handleRemarks(event) {
        this.remarks = event.target.value;
    }
    handleConfirm(event) {
        this.documentConfirmed = event.target.checked;
    }
}