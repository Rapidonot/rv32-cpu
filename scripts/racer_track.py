import math,sys
T=[(0,0,0),(0,80,1),(15,155,6),(75,200,11),(150,195,9),(195,140,3),(185,65,0),(215,0,-3),
   (205,-70,-4),(150,-115,0),(85,-100,5),(40,-140,6),(-30,-150,2),(-80,-100,-1),(-75,-40,0),(-25,-55,0)]
if len(sys.argv)>1: exec(open(sys.argv[1]).read())
N=len(T);S=16
P=[]
for c in range(N):
    p0,p1,p2,p3=T[c-1],T[c],T[(c+1)%N],T[(c+2)%N]
    for j in range(S):
        j2=j*j;j3=j2*j
        w=[-j3+2*S*j2-S*S*j,3*j3-5*S*j2+2*S**3,-3*j3+4*S*j2+S*S*j,j3-S*j2]
        P.append(tuple(sum(w[k]*p[i] for k,p in enumerate((p0,p1,p2,p3)))/8192 for i in range(3)))
n=len(P)
seg=[math.dist(P[i][:2],P[(i+1)%n][:2]) for i in range(n)]
print("length %.0f m, pieces %.1f to %.1f m"%(sum(seg),min(seg),max(seg)))
minr=1e9
for i in range(n):
    a,b,c=P[i-1],P[i],P[(i+1)%n]
    h1=math.atan2(b[0]-a[0],b[1]-a[1]);h2=math.atan2(c[0]-b[0],c[1]-b[1])
    d=(h2-h1+math.pi)%(2*math.pi)-math.pi
    if abs(d)>1e-9:
        r=seg[i]/abs(d)
        if r<minr:minr=r;mi=i
slope=max(abs(P[(i+1)%n][2]-P[i][2])/seg[i] for i in range(n))
print("least radius %.1f m at piece %d %s, steepest %.1f%%"%(minr,mi,P[mi][:2],slope*100))
# nearest approach of non-neighbouring pieces
best=1e9
for i in range(n):
    for j in range(i+1,n):
        if min(j-i,n-(j-i))>24:
            d=math.dist(P[i][:2],P[j][:2])
            if d<best:best=d;bi=(i,j)
print("nearest approach of two stretches %.1f m"%best,bi)
