import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';

export default class BookingFormLauncher extends NavigationMixin(LightningElement) {
    @api recordId;
    @api objectApiName;

    @api invoke() {
        this[NavigationMixin.Navigate]({
            type: 'standard__component',
            attributes: { componentName: 'c__bookingFormAura' },
            state: { c__recordId: this.recordId, c__objectApiName: this.objectApiName }
        });
    }
}