# Built-in I2C-HID keyboard (kernel name "hid-over-i2c 0CF2:9050 Keyboard").
# Only marks it as the internal keyboard. The Android docs say keyboards normally need no IDC;
# in particular nothing here forces a touch device type. If another keyboard variant reports a
# different product ID, copy this file to Vendor_0cf2_Product_<id>.idc.
device.internal = 1
