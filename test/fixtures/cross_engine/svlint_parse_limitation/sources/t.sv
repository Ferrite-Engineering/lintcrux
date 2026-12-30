module t #(parameter int W = 2) (input logic a, output logic y);
    if (!(W inside {2, 4})) begin : g_bad_w
        $error("W must be 2 or 4");
    end
    assign y = a;
endmodule
