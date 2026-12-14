// Verilator harness: drives clock and reset for tb_npu_soc until it calls $finish.
#include "Vtb_npu_soc.h"
#include "verilated.h"

double sc_time_stamp() { return 0; }

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vtb_npu_soc* top = new Vtb_npu_soc;
    top->clk = 0;
    top->rst = 1;
    for (int i = 0; i < 8; i++) {
        top->clk = !top->clk;
        top->eval();
    }
    top->rst = 0;
    while (!Verilated::gotFinish()) {
        top->clk = !top->clk;
        top->eval();
    }
    top->final();
    delete top;
    return 0;
}
