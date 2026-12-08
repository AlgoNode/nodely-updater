# QR Code Model 2, versions 5 and 9, byte mode, error correction L, mask 0.
# Input is one ASCII Pera payment URI or a 25-word recovery phrase. Output includes the quiet zone.
function xor8(a,b) { return 16*nx[int(a/16),int(b/16)]+nx[a%16,b%16] }
function bits(v,n, i) {
    for(i=n-1;i>=0;i--) {
        byte=int(bitpos/8); data[byte]=2*data[byte]+int(v/2^i)%2
        bitpos++
    }
}
function mul(a,b) { return a && b ? exp2[(log2[a]+log2[b])%255] : 0 }
function finder(cx,cy, x,y,d) {
    for(y=-4;y<=4;y++) for(x=-4;x<=4;x++) {
        if(cx+x<0 || cy+y<0 || cx+x>=size || cy+y>=size) continue
        d=(x*x>y*y?x*x:y*y); grid[cx+x,cy+y]=(d!=4 && d!=16)
    }
}
function fmt(i) { return int(30660/2^i)%2 } # 0x77c4
BEGIN {
    size=37; blocks=1; blocklen=108; parity=26
    for(i=0;i<16;i++) for(j=0;j<16;j++) {
        v=0; for(k=1;k<=8;k*=2) if(int(i/k)%2!=int(j/k)%2) v+=k
        nx[i,j]=v
    }
    v=1
    for(i=0;i<255;i++) { exp2[i]=v; log2[v]=i; v=(v>=128?xor8(2*v%256,29):2*v) }
    for(i=0;i<128;i++) ord[sprintf("%c",i)]=i
}
{
    if(NR!=1) exit 1
    if(recovery) {
        if(NF!=25 || length($0)>224 || $0 !~ /^[a-z]+( [a-z]+)*$/) exit 1
        size=53; blocks=2; blocklen=116; parity=30
    } else if(length($0)>106 || $0 !~ /^perawallet:\/\/[A-Z2-7]+\?amount=[1-9][0-9]*$/) exit 1
    bits(4,4); bits(length($0),8)
    for(i=1;i<=length($0);i++) bits(ord[substr($0,i,1)],8)
    bits(0,4)
    for(i=int(bitpos/8);i<blocks*blocklen;i++) { data[i]=(pad%2?17:236); pad++ }
    # Reed-Solomon blocks over GF(256), primitive polynomial 0x11d.
    gen[0]=1
    for(i=0;i<parity;i++) {
        for(j=i+1;j>0;j--) gen[j]=xor8(gen[j]+0,mul(gen[j-1],exp2[i]))
    }
    for(block=0;block<blocks;block++) {
        for(j=0;j<=parity;j++) ecc[j]=0
        for(i=0;i<blocklen;i++) {
            v=data[block*blocklen+i]
            stream[i*blocks+block]=v
            lead=xor8(v,ecc[0])
            for(j=0;j<parity;j++) ecc[j]=xor8(ecc[j+1],mul(lead,gen[j+1]))
        }
        for(j=0;j<parity;j++) stream[(blocklen+j)*blocks+block]=ecc[j]
    }
    for(i=0;i<size;i++) { grid[6,i]=grid[i,6]=(i%2==0) }
    finder(3,3); finder(size-4,3); finder(3,size-4)
    # Alignment patterns at the Cartesian product of centers, except at finders.
    last=size-7; step=(recovery?20:24)
    for(cy=6;cy<=last;cy+=step) for(cx=6;cx<=last;cx+=step) {
        if((cx==6 && (cy==6 || cy==last)) || (cx==last && cy==6)) continue
        for(y=-2;y<=2;y++) for(x=-2;x<=2;x++) grid[cx+x,cy+y]=(x*x==4 || y*y==4 || (!x && !y))
    }
    if(recovery) for(i=0;i<18;i++) {
        x=size-11+i%3; y=int(i/3); grid[x,y]=grid[y,x]=int(39577/2^i)%2
    }
    for(i=0;i<6;i++) grid[8,i]=fmt(i)
    grid[8,7]=fmt(6); grid[8,8]=fmt(7); grid[7,8]=fmt(8)
    for(i=9;i<15;i++) grid[14-i,8]=fmt(i)
    for(i=0;i<8;i++) grid[size-1-i,8]=fmt(i)
    for(i=8;i<15;i++) grid[8,size-15+i]=fmt(i)
    grid[8,size-8]=1
    up=1; pos=0
    for(right=size-1;right>0;right-=2) {
        if(right==6) right--
        for(i=0;i<size;i++) for(j=0;j<2;j++) {
            y=(up?size-1-i:i); x=right-j
            if((x,y) in grid) continue
            bit=int(stream[int(pos/8)]/2^(7-pos%8))%2; pos++
            grid[x,y]=(bit!=((x+y)%2==0))
        }
        up=!up
    }
    for(y=-4;y<size+4;y++) {
        row=""; for(x=-4;x<size+4;x++) row=row (grid[x,y]?1:0)
        print row
    }
}
