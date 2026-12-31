# Custom Parts

## Package a selection as a chip
Select parts and choose **Circuit → Package Selection as Custom IC…**. The group becomes one reusable part whose pins map to pins inside it.

## Part Designer
**Circuit → Part Designer…** draws a part from scratch: symbol drawing, pins, typed properties and a PCB footprint. Save, or save and place. Designed parts are stored in the document. Remove the copies from the circuit before deleting a part.

## From SPICE files
**File → Import SPICE Netlist or Model…** reads `.cir`, `.lib` and `.mod` files. A file that holds only `.SUBCKT` or `.MODEL` definitions adds custom ICs to the open document. See [SPICE import](SPICE-and-Engineering-Export).

Custom ICs cannot be flipped.
