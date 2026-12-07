// Verilator harness: drives the clock for tb_board until it calls $finish.
#include "Vtb_board.h"
#include "verilated.h"

double sc_time_stamp() { return 0; }

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vtb_board* top = new Vtb_board;
    top->clk = 0;
    top->hold_finish = 0;
    while (!Verilated::gotFinish()) {
        top->clk = !top->clk;
        top->eval();
    }
    top->final();
    delete top;
    return 0;
}
