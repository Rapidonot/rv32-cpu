// Verilator harness: drives the fast clock for tb_vboard until it calls $finish.
#include "Vtb_vboard.h"
#include "verilated.h"

double sc_time_stamp() { return 0; }

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vtb_vboard* top = new Vtb_vboard;
    top->fast = 0;
    while (!Verilated::gotFinish()) {
        top->fast = !top->fast;
        top->eval();
    }
    top->final();
    delete top;
    return 0;
}
